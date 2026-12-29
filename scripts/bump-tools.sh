#!/usr/bin/env bash
# Moves the repo to a newly built tools image. Two steps, so only the second one needs a token:
#   bump-tools.sh wait <commit> <file>  waits until the image of <commit> is signed, writes its name to <file>
#   bump-tools.sh propose <file>        opens a pull request with that image
# Needs REPO_URL, `propose` also TOKEN_FILE. The host of REPO_URL is the registry too.
set -euo pipefail

url=${REPO_URL%.git}
host=${url#*://}
path=${host#*/}
host=${host%%/*}
api=${url%"$path"}api/v1/repos/$path
name=$host/tekton/tools

build_failed() {
    curl -fsS "$api/commits/$1/status" |
        jq -e '.statuses // [] | any(.context == "Pipelines as Code CI / build-tools"
            and (.status == "failure" or .status == "error"))' >/dev/null
}

# Without a signature and provenance Kyverno would block the image, and with it every `check`.
verified_digest() {
    local flags=(--key cosign.pub --rekor-threshold=0) digest  # nothing is sent to Rekor
    digest=$(cosign verify "${flags[@]}" --output json "$1" |
        jq -er '.[0].critical.image["docker-manifest-digest"]') || return
    cosign verify-attestation "${flags[@]}" --type slsaprovenance1 "$name@$digest" >/dev/null || return
    echo "$digest"
}

wait_for_image() {
    local commit=$1 out=$2 log digest
    log=$(mktemp)
    until digest=$(verified_digest "$name:$commit" 2>"$log"); do
        if build_failed "$commit"; then
            echo "build-tools failed, there is no new image"
            exit 1
        fi
        if ((SECONDS > ${WAIT_SECONDS:-1080})); then
            echo "no signed image after $SECONDS s, last answer:"
            cat "$log"
            exit 1
        fi
        sleep 10
    done
    echo "$name:$commit@$digest" | tee "$out"
}

propose() {
    local image commit branch title files
    image=$(<"$1")
    commit=${image#"$name:"}
    commit=${commit%@*}
    branch=bump/tools-${commit:0:7}
    title="chore(images): update tools to ${commit:0:7}"

    git fetch --quiet origin main
    git checkout --quiet -B "$branch" origin/main
    mapfile -t files < <(git grep -lE "$name:[0-9a-f]{40}@sha256:[0-9a-f]{64}" -- .tekton kubernetes)
    sed -i -E "s|$name:[0-9a-f]{40}@sha256:[0-9a-f]{64}|$image|" "${files[@]}"
    if git diff --quiet; then
        echo "main already uses this image"
        return
    fi
    git diff --stat
    git -c user.name=tekton -c "user.email=tekton@noreply.$host" \
        commit --quiet --message "$title" -- "${files[@]}"

    # The token goes through a file and a pipe, never through arguments that `ps` shows.
    # shellcheck disable=SC2016  # git runs the helper, so it expands TOKEN_FILE
    git -c credential.helper= \
        -c credential.helper='!f() { echo username=tekton; echo "password=$(cat "$TOKEN_FILE")"; }; f' \
        push --quiet origin "$branch"
    jq -n --arg title "$title" --arg head "$branch" --arg image "$image" '{
        base: "main", $head, $title,
        body: "Nowy obraz z narzędziami, zbudowany z `main`:\n\n`\($image)`\n\nPodpis i pochodzenie sprawdzone. `check` w tym PR działa już w nowym obrazie. Po scaleniu Flux przestawi na niego Forgejo runnera."
    }' | curl -fsS --config <(printf 'header = "Authorization: token %s"\n' "$(<"$TOKEN_FILE")") \
        --json @- "$api/pulls" | jq -r .html_url
}

case ${1:-} in
    wait) wait_for_image "$2" "$3" ;;
    propose) propose "$2" ;;
    *) sed -n '2,5s/^# //p' "$0"; exit 2 ;;
esac
