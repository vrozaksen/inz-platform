set shell := ['bash', '-euo', 'pipefail', '-c']

# Tool versions come from .mise.toml, not from the user's PATH.
x := 'mise exec --'
cluster := 'inz'
node := '10.50.0.10'
kubernetes := '1.37.1'
config := 'talos/clusterconfig/vostro.yaml'

[private]
default:
    @just --list

# Create talos/secrets.sops.yaml (once per cluster)
talos-secrets:
    #!/usr/bin/env bash
    set -euo pipefail
    test ! -e talos/secrets.sops.yaml
    umask 077
    tmp=$(mktemp -d -p "${XDG_RUNTIME_DIR:?}")  # tmpfs: plaintext never reaches the disk
    trap 'rm -rf "$tmp"' EXIT
    {{ x }} talosctl gen secrets -o "$tmp/secrets.yaml"
    {{ x }} sops encrypt --filename-override talos/secrets.sops.yaml "$tmp/secrets.yaml" > "$tmp/out"
    install -m 0644 "$tmp/out" talos/secrets.sops.yaml

# Render the machine config and talosconfig (both git-ignored)
talos-config:
    #!/usr/bin/env bash
    set -euo pipefail
    umask 077
    mkdir -p talos/clusterconfig
    gen() {
        {{ x }} talosctl gen config {{ cluster }} https://{{ node }}:6443 --force \
            --with-secrets <({{ x }} sops decrypt talos/secrets.sops.yaml) \
            --talos-version v1.14 --kubernetes-version {{ kubernetes }} \
            --with-docs=false --with-examples=false "$@"
    }
    patches=()
    for f in talos/patches/*.yaml talos/nodes/vostro.yaml; do patches+=(--config-patch-control-plane "@$f"); done
    gen "${patches[@]}" -t controlplane -o {{ config }}
    gen -t talosconfig -o talosconfig
    {{ x }} talosctl --talosconfig talosconfig config endpoint {{ node }}
    {{ x }} talosctl --talosconfig talosconfig config node {{ node }}
    {{ x }} talosctl validate --mode metal --strict -c {{ config }}

# Show disks and network cards of a machine in maintenance mode
talos-inspect ip:
    {{ x }} talosctl get disks --insecure -n {{ ip }}
    {{ x }} talosctl get links --insecure -n {{ ip }}

# First install. ERASES the disk selected in talos/nodes/vostro.yaml
[confirm('This erases the disk selected in talos/nodes/vostro.yaml. Continue? [y/N]')]
talos-install ip: talos-config
    {{ x }} talosctl apply-config --insecure -n {{ ip }} -f {{ config }}

# Apply config changes to the running node
talos-apply: talos-config
    {{ x }} talosctl apply-config -f {{ config }}

# Start etcd (once) and fetch the kubeconfig
talos-bootstrap:
    {{ x }} talosctl bootstrap
    {{ x }} talosctl kubeconfig --force ./kubeconfig

# Install Cilium. Flux takes it over later
bootstrap-cilium:
    {{ x }} kubectl apply --server-side -k kubernetes/core/kube-system/gateway-api/app
    {{ x }} helmfile -f bootstrap/helmfile.yaml -l name=cilium sync
    {{ x }} kubectl apply --server-side --field-manager=kustomize-controller -k kubernetes/core/kube-system/cilium/config

# Install Flux and give it the age key. From here Git drives the cluster
bootstrap-flux:
    {{ x }} kubectl create namespace flux-system --dry-run=client -o yaml | {{ x }} kubectl apply --server-side -f -
    {{ x }} kubectl -n flux-system create secret generic sops-age \
        --from-file=age.agekey="$HOME/.config/sops/age/inz-platform-flux.agekey" \
        --dry-run=client -o yaml | {{ x }} kubectl apply --server-side -f -
    {{ x }} helmfile -f bootstrap/helmfile.yaml -l namespace=flux-system sync

# List archived pipeline runs, newest first. With the last column as argument, print the log of that run
runs log='':
    #!/usr/bin/env bash
    set -euo pipefail
    {{ x }} kubectl -n tekton-pipelines port-forward svc/tekton-results-api-service 18443:8080 >/dev/null &
    trap 'kill %1' EXIT
    token=$({{ x }} kubectl -n tekton-pipelines create token tekton-results-reader --duration 10m)
    for _ in {1..50}; do (: </dev/tcp/127.0.0.1/18443) 2>/dev/null && break; sleep 0.2; done
    # The certificate is self-signed. port-forward already goes through the API server over TLS.
    get() {
        curl -fsSk -H @<(echo "Authorization: Bearer $token") \
            -G "https://127.0.0.1:18443/apis/results.tekton.dev/v1alpha2/parents/ci/results/$1" "${@:2}"
    }
    log={{ quote(log) }}
    if [[ -n "$log" ]]; then get "$log"; exit; fi
    get -/records -d page_size=100 --data-urlencode 'order_by=create_time desc' \
        --data-urlencode 'filter=data_type == "tekton.dev/v1.PipelineRun"' |
        {{ x }} jq -r '.records[]? | (.name | sub("^ci/results/"; "") | sub("/records/"; "/logs/")) as $log
            | .data.value | @base64d | fromjson
            | [.status.startTime, .metadata.name, .status.conditions[0].reason, $log] | @tsv'

# Check the repo before a commit
check:
    #!/usr/bin/env bash
    set -euo pipefail
    for k in $(find kubernetes -name kustomization.yaml -printf '%h\n'); do
        echo "$k"; {{ x }} kustomize build "$k" >/dev/null
    done
    # Layers have no kustomization.yaml, Flux generates it.
    for l in kubernetes/flux/cluster/*.yaml; do
        [[ "$l" == */kustomization.yaml ]] && continue
        n=$(basename "$l" .yaml); echo "layer $n"
        {{ x }} flux build kustomization "$n" --path "kubernetes/$n" --kustomization-file "$l" --dry-run >/dev/null
    done
    {{ x }} helmfile -f bootstrap/helmfile.yaml template >/dev/null
    # Bootstrap and Flux must install the same chart versions.
    {{ x }} yq '.releases[] | .namespace + "/" + .name + " " + .version' bootstrap/helmfile.yaml |
        while read -r app version; do
            tag=$({{ x }} yq '.spec.ref.tag' "kubernetes/core/$app/app/ocirepository.yaml")
            [[ "$tag" == "$version" ]] || { echo "$app: helmfile $version, Flux $tag"; exit 1; }
        done
    # Only what git would commit; the rendered configs hold real secrets and are ignored.
    git ls-files -z --cached --others --exclude-standard |
        while IFS= read -r -d '' f; do if [[ -f "$f" ]]; then cat "$f"; fi; done |
        {{ x }} gitleaks stdin --redact --no-banner
