#!/usr/bin/env bash
# Runs the same work in Tekton and in Forgejo Actions, in turns, one CSV row per run.
#
#   bench.sh run cpython|check <rounds> <directory>
#   bench.sh summary <file.csv>
#
# What each column means and how it is measured: docs/pomiary.md
set -euo pipefail
export LC_ALL=C  # a decimal point in $EPOCHREALTIME, whatever the system language

settle=35       # after a run: Prometheus has to read the final values
idle_time=300   # before the series: how much CPU the node uses with no runs
run_timeout=2400
min_samples=3   # fewer memory samples than this say nothing about the peak
prometheus=/api/v1/namespaces/observability/services/kube-prometheus-stack-prometheus:9090/proxy/api/v1
columns=started,round,system,status,push_s,pod_created_s,pod_running_s,pod_done_s,total_s
columns+=,download_s,unpack_s,configure_s,compile_s,test_s,overhead_s
columns+=,mem_peak_mib,mem_samples,cpu_run_s,cpu_ci_s,pod,image

die() { echo "bench: $*" >&2; exit 1; }
calc() { awk "BEGIN { printf \"%.${2:-2}f\", $1 }"; }

# Value of a PromQL expression at a point in time, empty when there is no data.
prom() {
    local query
    query=$(jq -rn --arg q "$1" '$q | @uri')
    kubectl get --raw "$prometheus/query?query=$query&time=$2" | jq -r '.data.result[0].value[1] // ""'
}

# Peak memory of the pod in MiB (empty for too few samples) and the number of samples.
pod_memory() {
    local query
    query="container_memory_working_set_bytes{namespace=\"$1\",pod=\"$2\",container=\"\",image=\"\"}[$3s]"
    kubectl get --raw "$prometheus/query?query=$(jq -rn --arg q "$query" '$q | @uri')&time=$4" |
        jq -r --argjson min "$min_samples" '[.data.result[].values[][1] | tonumber | select(. > 0)]
            | "\(if length >= $min then max / 1048576 | round else "" end),\(length)"'
}

# CPU seconds used by the whole node so far, and when Prometheus read them.
node_cpu() {
    echo "$(prom 'sum(node_cpu_seconds_total{mode!~"idle|iowait"})' "$1")" \
        "$(prom 'max(timestamp(node_cpu_seconds_total))' "$1")"
}

# Newest commit status as "id state url". Both systems report their result this way.
newest_status() {
    curl -fsS --max-time 10 "$api/statuses/$sha?sort=highestindex&limit=10" |
        jq -r 'max_by(.id) // {id: 0} | "\(.id) \(.status // "none") \(.target_url // "-")"'
}

# Pod events of a namespace with the time they arrived here.
watch_pods() {
    kubectl -n "$1" get pods --watch-only --output-watch-events -o json |
        jq --unbuffered -r '[.type, .object.metadata.name, .object.status.phase // "-",
            (if .object.metadata.deletionTimestamp then "deleting" else "-" end),
            .object.spec.containers[-1].image] | join(" ")' |
        while read -r line; do echo "$EPOCHREALTIME $line"; done
}

preflight() {
    local tool active date skew
    for tool in curl git jq kubectl; do command -v "$tool" >/dev/null || die "$tool is missing"; done

    git fetch --quiet origin main
    sha=$(git rev-parse origin/main)
    origin=$(git remote get-url origin)
    [[ $origin =~ ^(https://[^/@]+)/(.+)\.git$ ]] || die "unexpected origin address"
    forgejo=${BASH_REMATCH[1]}
    api=$forgejo/api/v1/repos/${BASH_REMATCH[2]}

    active=$(kubectl get pods -A -o json | jq -r '.items[]
        | select(.metadata.namespace == "ci" or (.metadata.name | test("^forgejo-runner-task-")))
        | select(.status.phase == "Pending" or .status.phase == "Running") | .metadata.name')
    [ -z "$active" ] || die "something is already running: $active"

    # Times of the runs are taken here, metrics are stamped on the node.
    date=$(curl -fsS --max-time 10 -D - -o /dev/null "$api" | sed -n 's/^[Dd]ate: //p' | tr -d '\r')
    skew=$(($(date +%s) - $(date -d "$date" +%s)))
    [ "${skew#-}" -le 2 ] || die "clocks differ by $skew s"

    [ -n "$(prom 'node_cpu_seconds_total{cpu="0",mode="idle"}' "$EPOCHSECONDS")" ] || die "no metrics in Prometheus"
}

describe() {
    echo "workload: $workload"
    echo "rounds: $rounds, plus round 0 as a warm-up"
    echo "commit: $sha"
    echo "started: $(date -Is)"
    kubectl get nodes -o json | jq -r '.items[0].status
        | "node: \(.capacity.cpu) CPU, \(.capacity.memory), \(.nodeInfo.osImage), Kubernetes \(.nodeInfo.kubeletVersion), kernel \(.nodeInfo.kernelVersion)"'
    kubectl get tektonconfig config -o json | jq -r '"tekton operator: \(.status.version // .metadata.labels["operator.tekton.dev/release"])"'
    kubectl -n forgejo-runner get deploy forgejo-runner -o json |
        jq -r '.spec.template.spec | (.initContainers // []) + .containers | .[].image | "runner image: \(.)"'
}

# Time of the first matching pod event, in seconds since the push.
event_at() {
    local at
    at=$(awk -v pod="$pod" "\$3 == pod && ($1) { print \$1; exit }" "$log.pods")
    [ -z "$at" ] || calc "$at - $t0"
}

run_one() {
    local round=$1 system=$2 namespace controllers finished branch last id state url
    local t0 pushed end from to pod image total row phase value work=0 overhead=''
    local log=$dir/$workload-$round-$system

    # shellcheck disable=SC2016  # awk conditions, not shell variables
    if [ "$system" = tekton ]; then
        namespace=ci
        controllers='namespace=~"tekton-pipelines|tekton-operator"'
        finished='$4 == "Succeeded" || $4 == "Failed"'
    else
        namespace="forgejo-runner"
        controllers='namespace="forgejo-runner",pod!~"forgejo-runner-task-.*"'
        finished='$5 == "deleting" || $2 == "DELETED"'  # the plugin deletes the pod right after the job
    fi
    branch=bench/$system$suffix/$series-$round

    watch_pods "$namespace" >"$log.pods" 2>"$log.err" &
    watcher=$!
    sleep 2
    read -r last _ < <(newest_status)
    from=$(node_cpu "$EPOCHSECONDS")

    t0=$EPOCHREALTIME
    git push --quiet origin "$sha:refs/heads/$branch"
    pushed=$EPOCHREALTIME
    branches+=("$branch")
    while :; do
        read -r id state url < <(newest_status || echo "$last none -")
        end=$EPOCHREALTIME
        if [ "$id" -gt "$last" ] && [ "$state" != pending ]; then break; fi
        [ "$(calc "$end - $t0" 0)" -lt "$run_timeout" ] || die "$branch did not finish"
        sleep 0.5
    done
    sleep "$settle"
    stop_watching

    pod=$(awk '$2 == "ADDED" { print $3; exit }' "$log.pods")
    [ -n "$pod" ] || die "no pod seen for $branch"
    image=$(awk -v pod="$pod" '$3 == pod { sub(/.*@sha256:/, "", $6); print substr($6, 1, 12); exit }' "$log.pods")
    total=$(calc "$end - $t0")

    if [ "$system" = tekton ]; then
        kubectl -n "$namespace" logs "$pod" --all-containers --timestamps >"$log.log"
    else
        curl -fsS --max-time 30 "$forgejo$url/attempt/1/logs" >"$log.log"
    fi

    row=$(date -d "@$t0" -Is),$round,$system,$state,$(calc "$pushed - $t0")
    # shellcheck disable=SC2016
    row+=,$(event_at 1),$(event_at '$4 == "Running"'),$(event_at "$finished"),$total
    for phase in download unpack configure compile test; do
        value=$(awk -v phase="$phase" '$2 == phase && $4 == "s" { print $3; exit }' "$log.log")
        row+=,$value
        work=$(calc "$work + ${value:-0}")
    done
    [ "$work" = 0.00 ] || overhead=$(calc "$total - $work")
    row+=,$overhead

    to=$(node_cpu "$EPOCHSECONDS")
    end=${to#* }
    row+=,$(pod_memory "$namespace" "$pod" "$(calc "$end - $t0" 0)" "$end")
    row+=,$(calc "(${to% *} - ${from% *}) - $idle_cpu * (${to#* } - ${from#* })" 1)
    value="sum(container_cpu_usage_seconds_total{$controllers,container!=\"\"})"
    row+=,$(calc "$(prom "$value" "$end") - $(prom "$value" "$t0")")

    echo "$row,$pod,$image" | tee -a "$csv"
}

stop_watching() {
    [ -n "$watcher" ] || return 0
    pkill -P "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true
    watcher=''
}

cleanup() {
    stop_watching
    [ ${#branches[@]} -eq 0 ] || git push --quiet origin --delete "${branches[@]}" || true
}

run() {
    [ $# -eq 3 ] || die "usage: bench.sh run cpython|check <rounds> <directory>"
    workload=$1 rounds=$2
    case $workload in
        cpython) suffix='' ;;
        check) suffix=-check ;;
        *) die "unknown workload: $workload" ;;
    esac
    [[ $rounds =~ ^[1-9][0-9]*$ ]] || die "rounds must be a positive number"
    preflight

    series=$(date +%Y%m%d-%H%M%S)
    dir=$3/$series-$workload
    csv=$dir/runs.csv
    mkdir -p "$dir"
    describe >"$dir/info.txt"
    echo "$columns" >"$csv"
    branches=() watcher=''
    trap cleanup EXIT

    echo "measuring the idle node for $idle_time s"
    local before after round
    before=$(node_cpu "$EPOCHSECONDS")
    sleep "$idle_time"
    after=$(node_cpu "$EPOCHSECONDS")
    idle_cpu=$(calc "(${after% *} - ${before% *}) / (${after#* } - ${before#* })" 4)
    echo "idle node: $idle_cpu CPU" | tee -a "$dir/info.txt"

    # The order changes every round, so neither system always goes first.
    for ((round = 0; round <= rounds; round++)); do
        if ((round % 2)); then
            run_one "$round" actions
            run_one "$round" tekton
        else
            run_one "$round" tekton
            run_one "$round" actions
        fi
    done
    echo "finished: $(date -Is)" >>"$dir/info.txt"
    summary "$csv" | tee "$dir/summary.txt"
}

# Median, minimum and maximum of the successful runs, without the warm-up.
summary() {
    [ $# -eq 1 ] || die "usage: bench.sh summary <file.csv>"
    jq -Rrn '
        def median: sort | if length % 2 == 1 then .[length / 2 | floor] else (.[length / 2 - 1] + .[length / 2]) / 2 end;
        def pad($n): tostring | . + (" " * ([$n - length, 1] | max));
        [inputs | split(",")] | .[0] as $names
        | [.[1:][] | [$names, .] | transpose | map({(.[0]): .[1]}) | add | select(.round != "0")]
        | (map(select(.status != "success")) | length) as $failed
        | map(select(.status == "success")) as $runs
        | (["column" | pad(16)] + (["system", "n", "median", "min", "max"] | map(pad(10))) | add),
          ($names[4:-2][] as $name | ("tekton", "actions") as $system
            | [$runs[] | select(.system == $system) | .[$name] | select(. != "") | tonumber]
            | select(length > 0)
            | [$name | pad(16)] + ([$system, length, (median * 100 | round / 100), min, max] | map(pad(10))) | add),
          "failed runs, not counted: \($failed)"
    ' "$1"
}

case ${1:-} in
    run | summary) "$@" ;;
    *) die "usage: bench.sh run cpython|check <rounds> <directory> | bench.sh summary <file.csv>" ;;
esac
