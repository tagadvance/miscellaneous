#!/bin/bash

source "$(dirname "$(readlink -f "$0")")/ntfy.sh"

##
## https://noted.lol/hdd-health-alerts-using-n8n-and-ntfy/
##

smartctl=/usr/sbin/smartctl
all_passed=true;
notify_failed=false;
checked=0;

if ! disks=$(lsblk -dn -o NAME,TYPE); then
  ntfy_critical homelab "$HOSTNAME: Could not list drives.";
  exit 1
fi

for d in $(awk '$2 == "disk" {print $1}' <<< "$disks" | grep -vE '^(loop|loop[0-9]+|zram[0-9]+)$'); do
  checked=$((checked + 1));
  # ATA and NVMe: "SMART overall-health self-assessment test result: PASSED", SAS: "SMART Health Status: OK"
  status=$($smartctl --health /dev/$d | awk '/SMART (overall-health|Health Status)/ {sub(/^[^:]*: */, ""); print}');
  if [[ -z "$status" ]]; then
    all_passed=false;
    ntfy_warning homelab "$HOSTNAME $d: SMART health is unavailable" || notify_failed=true;
    continue
  elif [[ "$status" != "PASSED" && "$status" != "OK" ]]; then
    all_passed=false;
    ntfy_critical homelab "$HOSTNAME $d: $status" || notify_failed=true;
    continue
  fi

  if [[ $d == nvme* ]]; then
    tempC=$($smartctl --attributes /dev/$d | awk -F: '/Temperature/ {gsub(/ /,"",$2); print $2}');
    tempC=${tempC:-0};
    poh=$($smartctl --attributes /dev/$d | awk -F: '/Power On Hours/ {gsub(/ /,"",$2); print $2}');
    poh=${poh:-0};
  else
    reallocated=$($smartctl --attributes /dev/$d | awk '/Reallocated_Sector_Ct/ {print $10}');
    reallocated=${reallocated:-0};
    tempC=$($smartctl --attributes /dev/$d | awk '/Temperature_Celsius/ {print $10}');
    tempC=${tempC:-0};
    poh=$($smartctl --attributes /dev/$d | awk '/Power_On_Hours/ {print $10}');
    poh=${poh:-0};
    cps=$($smartctl --attributes /dev/$d | awk '/Current_Pending_Sector/ {print $10}');
    cps=${cps:-0};
    ou=$($smartctl --attributes /dev/$d | awk '/Offline_Uncorrectable/ {print $10}');
    ou=${ou:-0};
    if [[ $reallocated -gt 0 || $cps -gt 0 || $ou -gt 0 ]]; then
      all_passed=false;
      ntfy_warning homelab "$HOSTNAME $d: $status (Temp: ${tempC}C, POH: $poh, Reallocated: $reallocated CPS: $cps, OU: $ou)" || notify_failed=true;
    fi;
  fi;
done;

if [[ $checked -eq 0 ]]; then
  all_passed=false;
  ntfy_critical homelab "$HOSTNAME: No drives were checked." || notify_failed=true;
fi

if [[ "$1" != "--quiet" && $all_passed == true ]]; then
  ntfy_trace homelab "$HOSTNAME All drives are healthy." || notify_failed=true;
fi

if [[ $all_passed != true || $notify_failed == true ]]; then
  exit 1
fi
