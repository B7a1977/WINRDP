#!/bin/bash
# Turns compiler and test errors from a log into GitHub annotations.
grep -E "error:|Fatal error|failed \(" "$1" | sort -u | head -10 | while IFS= read -r line; do
  echo "::error::${line//$'\r'/}"
done
exit 0
