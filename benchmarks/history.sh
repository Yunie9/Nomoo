#!/bin/sh
set -eu
LC_ALL=C awk 'BEGIN {
    for (i=1; i<=10000; i++)
        printf "nomoo %05d | abcdefghijklmnopqrstuvwxyz 0123456789\n", i
    print "NOMOO_HISTORY_END 10000"
}'
