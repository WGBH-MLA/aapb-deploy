#!/bin/bash
# WAF testing script for AAPB

HOST=$1

if [[ -z "$HOST" || $2 ]]; then
  echo "Usage: $0 <host>"
  exit 1
fi

req() { printf "%-10s " "$1"; curl -s -o /dev/null -w "%{http_code}\n" -A "${3:-Mozilla/5.0}" "$HOST$2"; }

req normal    "/catalog?q=public+radio&f%5Bmedia_type%5D%5B%5D=Sound&page=2"
req quoted    "/catalog?q=%22American+Experience%22"
req sqli      "/catalog?q=1%27%20OR%201%3D1--"
req xss       "/catalog?q=%3Cscript%3Ealert(1)%3C/script%3E"
req traversal "/catalog?f=../../etc/passwd"
req scanner   "/" "sqlmap/1.5"