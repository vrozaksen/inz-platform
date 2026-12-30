# inz-platform

Infrastruktura do pracy inżynierskiej: platforma CI/CD na Kubernetesie z otwartych komponentów CNCF,
wdrożona na jednym węźle (Dell Vostro SFF, i5-12400, 16 GB) w modelu GitOps.

Tekst pracy i notatki robocze nie są w tym repo.

## Struktura

| Katalog | Zawartość |
|---|---|
| `talos/` | konfiguracja Talos Linux: patche, plik węzła, zaszyfrowane sekrety klastra |
| `bootstrap/` | jednorazowa instalacja Cilium i Fluxa (helmfile) |
| `kubernetes/flux/` | Kustomizacje Fluxa (wejście do klastra) |
| `kubernetes/core/` | warstwa bazowa: Cilium, Flux, cert-manager, Kyverno, StorageClass, metrics-server |
| `kubernetes/platform/` | Forgejo, monitoring, Kanidm, Tekton, połączenie repo z pipeline'ami (`ci/`), runner Forgejo Actions |
| `.tekton/` | pipeline'y sprawdzające to repo |
| `images/` | obrazy kontenerów budowane przez pipeline'y |
| `.forgejo/workflows/` | te same zadania w Forgejo Actions, do porównania ([opis](docs/forgejo-actions.md)) |
| `docs/` | [szablony plików dla Fluxa](docs/szablony.md) i [pipeline'y w Tektonie](docs/tekton.md), [HTTPS](docs/https.md), [logowanie](docs/logowanie.md), [monitoring](docs/monitoring.md), [pomiary](docs/pomiary.md): układ plików i powody |
| `cosign.pub` | klucz publiczny do sprawdzania podpisów obrazów ([opis](docs/tekton.md#podpis-i-pochodzenie-obrazu)) |
| `justfile` | komendy: render configu, instalacja węzła, bootstrap, sprawdzenie repo |
| `scripts/` | skrypty pomocnicze, w tym pomiary |

## Zasady

- Zmiany trafiają do `main` przez pull request w Forgejo. Tekton sprawdza każdy z nich, a Flux wdraża dopiero `main` ([opis](docs/tekton.md)).
- Sekrety tylko zaszyfrowane SOPS + age (`*.sops.yaml`, reguły w `.sops.yaml`). W klastrze odszyfrowuje je Flux. Klucza prywatnego age nie ma w repo.
- `talosconfig` i `kubeconfig` są w `.gitignore`.
