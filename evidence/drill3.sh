#!/usr/bin/env bash
# One Task 3 run: reset, let the writer work, kill the primary with failover.sh running, measure.
run=$1; R=evidence/raw/t3-run$run
docker compose down -v >/dev/null 2>&1; echo db-primary > config/db_host
docker compose up -d >/dev/null 2>&1; sleep 25
./watch.sh http://localhost:8080/ > $R-watch.txt 2>&1 & WP=$!
./failover.sh > $R-failover.txt 2>&1 & FP=$!
sleep 5
echo "$(date +%T.%N | cut -c1-12) KILL db-primary" | tee $R-kill.txt
docker compose kill db-primary >/dev/null 2>&1
wait $FP
sleep 10; kill $WP; sleep 1
docker compose logs writer --no-log-prefix > $R-writer.txt 2>&1
grep -o 'wrote id=[0-9]*' $R-writer.txt | cut -d= -f2 | sort -n > $R-reported.txt
docker compose exec -T db-replica psql -U postgres -d app -tAc "select id from notes order by id" | tr -d '\r' > $R-present.txt
lost=$(comm -23 <(sort $R-reported.txt) <(sort $R-present.txt) | wc -l)
first_down=$(grep -v ' 200 .*db=ok' $R-watch.txt | grep -v SUMMARY | head -1 | cut -c1-12)
back=$(awk '/db=DOWN|HTTP|^.{13}(000|5)/{d=1} d && / 200 .*db=ok/{print substr($0,1,12); exit}' $R-watch.txt)
{ echo "run $run"; cat $R-kill.txt; cat $R-failover.txt
  echo "watch.sh: $(tail -1 $R-watch.txt)"
  echo "first db=ok after the failure: $back"
  echo "writer: reported committed rows=$(wc -l < $R-reported.txt), max reported id=$(tail -1 $R-reported.txt)"
  echo "new primary: rows=$(wc -l < $R-present.txt); reported-but-missing (RPO) = $lost rows"
  echo "writer around the failover:"; grep -E "FAILED|connected" $R-writer.txt | tail -4
} | tee $R-summary.txt
