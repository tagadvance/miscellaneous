#!/usr/bin/env -S java --source 17

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.UncheckedIOException;
import java.net.HttpURLConnection;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Predicate;
import java.util.function.Supplier;

/**
 * Send an alert via ntfy when the kernel kills a process because it is out of memory.
 */
final class OomDetection {

	private static final String DEFAULT_JOURNAL_DIRECTORY = "/var/log/journal";
	private static final String DEFAULT_HASH_DIRECTORY = ".ntfy";

	private static final String TOPIC = "homelab";
	private static final String SEARCH_STRING = "Killed process";

	private static final int CONNECT_TIMEOUT_MILLIS = 10_000;
	private static final int READ_TIMEOUT_MILLIS = 30_000;

	private static final String HOST = System.getenv("NTFY_HOST");
	private static final String BEARER_TOKEN = System.getenv("NTFY_BEARER_TOKEN");

	public static void main(final String[] args) throws IOException, InterruptedException {
		if (HOST == null || HOST.isBlank()) {
			System.err.println("Please set the NTFY_HOST environment variable.");
			System.exit(1);
		}
		// The HTTP client quotes an invalid header value, and so the token, in its exception.
		if (BEARER_TOKEN == null || !BEARER_TOKEN.matches("[!-~]+")) {
			System.err.println("Please set the NTFY_BEARER_TOKEN environment variable to a valid token.");
			System.exit(1);
		}

		final var journalKey = "--journal=";
		final var journalDirectory = new AtomicReference<>(DEFAULT_JOURNAL_DIRECTORY);
		final var deduplicationKey = "--hash=";
		final var deduplicationDirectory = new AtomicReference<>(DEFAULT_HASH_DIRECTORY);
		for (String arg : args) {
			if (arg.startsWith(journalKey)) {
				final var value = arg.substring(journalKey.length());
				journalDirectory.set(value);
			} else if (arg.startsWith(deduplicationKey)) {
				final var value = arg.substring(deduplicationKey.length());
				deduplicationDirectory.set(value);
			}
		}

		final Supplier<String> supplier = () -> {
			final var journal = journalDirectory.get();
			if (journal == null || !Files.isDirectory(Path.of(journal))) {
				System.err.println("Please specify a valid --journal argument.");
				System.exit(1);
			}

			return journal;
		};

		final var failed = new AtomicBoolean();
		final int status = journalctl(supplier.get(), line -> {
			try {
				final var path = Path.of(deduplicationDirectory.get());
				Files.createDirectories(path);

				process(path, line);
			} catch (final UnavailableException e) {
				System.err.println(e.getMessage() + "; not sending any more alerts in this run.");
				failed.set(true);
				return false;
			} catch (final Exception e) {
				System.err.println(e);
				failed.set(true);
			}
			return true;
		});
		if (status != 0) {
			System.err.println("journalctl exited with status " + status);
			failed.set(true);
		}

		if (failed.get()) {
			System.exit(1);
		}
	}

	/**
	 * Pass matching lines to the handler until it returns false.
	 *
	 * @return the exit status of journalctl, or 0 if the handler stopped early.
	 */
	private static int journalctl(final String journalDirectory,
		final Predicate<String> lineHandler) throws IOException, InterruptedException {
		final var command = new String[]{"/usr/bin/journalctl", "--directory", journalDirectory,
			"_TRANSPORT=kernel", "--since", "7 days ago"};
		final var process = new ProcessBuilder(command)
			.redirectError(ProcessBuilder.Redirect.INHERIT)
			.start();
		try (final var in = new BufferedReader(new InputStreamReader(process.getInputStream()))) {
			if (!in.lines().filter(line -> line.contains(SEARCH_STRING)).allMatch(lineHandler)) {
				process.destroyForcibly().waitFor();
				return 0;
			}
		}

		return process.waitFor();
	}

	private static void process(final Path deduplicationDirectory, final String line)
		throws NoSuchAlgorithmException, IOException, UnavailableException {
		final var digest = MessageDigest.getInstance("SHA-256");
		final var bytes = line.getBytes(StandardCharsets.UTF_8);
		final var encodedHash = digest.digest(bytes);
		final var hexFormat = HexFormat.of().withUpperCase();
		final var hex = hexFormat.formatHex(encodedHash);

		final var hexFile = deduplicationDirectory.resolve(hex);
		if (!Files.exists(hexFile)) {
			ntfy(TOPIC, line);
			Files.createFile(hexFile);
		}
	}

	private static void ntfy(final String topic, final String message)
		throws IOException, UnavailableException {
		final var scheme = HOST.matches("(?i)https?://.*") ? "" : "https://";
		final var host = "%s%s/%s".formatted(scheme, HOST.replaceAll("/+$", ""), topic);
		final var url = URI.create(host).toURL();

		final var connection = (HttpURLConnection) url.openConnection();
		connection.setConnectTimeout(CONNECT_TIMEOUT_MILLIS);
		connection.setReadTimeout(READ_TIMEOUT_MILLIS);
		// A followed redirect becomes a GET, whose 200 would look like a sent alert.
		connection.setInstanceFollowRedirects(false);
		connection.setDoOutput(true);
		connection.setRequestMethod("POST");
		connection.setRequestProperty("Authorization", "Bearer %s".formatted(BEARER_TOKEN));
		connection.setRequestProperty("Priority", "high");
		connection.setRequestProperty("Title", "Warning");
		connection.setRequestProperty("Tags", "Warning");
		try {
			final int responseCode;
			try {
				connection.connect();
				try (final var writer = new OutputStreamWriter(connection.getOutputStream())) {
					writer.write(message);
				}
				responseCode = connection.getResponseCode();
			} catch (final IOException e) {
				throw new UnavailableException("ntfy request failed: " + e);
			}

			if (responseCode < 200 || responseCode > 299) {
				final var error = "ntfy responded with HTTP status " + responseCode;
				if (responseCode < 400 || responseCode == 401 || responseCode == 403
					|| responseCode == 429 || responseCode >= 500) {
					throw new UnavailableException(error);
				}
				throw new IOException(error);
			}

			try (final var reader = new BufferedReader(
				new InputStreamReader(connection.getInputStream()))) {
				reader.lines().forEach(System.out::println);
			} catch (final IOException | UncheckedIOException e) {
				// The alert was accepted, so it still needs its marker.
				System.err.println("Could not read the ntfy response: " + e);
			}
		} finally {
			connection.disconnect();
		}
	}

	/**
	 * A failure that is likely to affect every alert.
	 */
	private static final class UnavailableException extends Exception {

		private UnavailableException(final String message) {
			super(message);
		}
	}

}
