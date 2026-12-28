# Szablony plików dla Fluxa

Każdy komponent ma ten sam układ plików, więc nowy dodaje się przez skopiowanie szablonu.
Przykład niżej to aplikacja `demo` w namespace `demo`, w warstwie `platform`.

```
kubernetes/platform/
└── demo/                       namespace
    ├── kustomization.yaml      lista aplikacji w namespace
    ├── namespace.yaml
    └── demo/                   aplikacja
        ├── ks.yaml             jak Flux ma ją wdrożyć
        └── app/                co zostaje wdrożone
            ├── kustomization.yaml
            ├── helmrelease.yaml
            └── ocirepository.yaml   (albo helmrepository.yaml)
```

## Dwa różne „Kustomization”

Nazwa jest ta sama, ale to dwie różne rzeczy:

| | `kustomization.yaml` | `ks.yaml` |
|---|---|---|
| `apiVersion` | `kustomize.config.k8s.io/v1beta1` | `kustomize.toolkit.fluxcd.io/v1` |
| Czym jest | plik narzędzia Kustomize, lista plików do złożenia | zasób w klastrze, zadanie dla Fluxa |
| Kto go czyta | Kustomize podczas budowania | kustomize-controller |
| Odpowiada na pytanie | jakie pliki należą do całości? | skąd, dokąd, w jakiej kolejności i jak często? |

Kolejność działania:

```
Git → ks "flux-system" → ks "core" / "platform" → ks aplikacji → HelmRelease → zasoby w klastrze
```

Aplikacja ma własny `ks.yaml`, a nie jest częścią jednego dużego zadania, dlatego:

- można ustalić kolejność (`dependsOn`),
- błąd w jednej aplikacji nie zatrzymuje niezależnych od niej,
- stan każdej aplikacji widać osobno w `flux get kustomizations`.

## `kustomization.yaml` namespace'u

Wymienia aplikacje w namespace. Wskazuje `ks.yaml`, a nie katalog `app/`: pliki z `app/`
ma wdrożyć osobne zadanie Fluxa.

```yaml
---
# kubernetes/platform/demo/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ./namespace.yaml
  - ./demo/ks.yaml
```

Lista jest jawna, więc plik, którego na niej nie ma, nie trafi do klastra.

Warstwa (`core/`, `platform/`) nie ma takiej listy. Gdy w katalogu brakuje `kustomization.yaml`,
Flux tworzy go sam i dołącza każdy podkatalog, który ma własny. Nowy namespace wystarczy więc dodać
jako katalog. Zwykły `kustomize build` tego nie potrafi, dlatego warstwy sprawdza `flux build`.

Nazwa pliku jest stała: Kustomize szuka dokładnie `kustomization.yaml`, więc np. `namespaces.yaml`
nie zadziała.

## `ks.yaml`

```yaml
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: demo
  namespace: flux-system
spec:
  dependsOn:
    - name: cert-manager
  interval: 1h
  path: ./kubernetes/platform/demo/demo/app
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system
  targetNamespace: demo
  timeout: 5m
  wait: true
```

| Pole | Po co |
|---|---|
| `namespace: flux-system` | wszystkie zadania są w jednym miejscu, obok źródła i klucza age |
| `dependsOn` | start dopiero, gdy wymienione zadania są gotowe; bez zależności pole się pomija |
| `interval` | co ile Flux sprawdza stan i cofa ręczne zmiany; nowy commit wdraża od razu po wykryciu |
| `path` | katalog z plikami aplikacji |
| `prune` | zasób usunięty z Gita znika z klastra; `false` tam, gdzie skasowanie odcięłoby klaster (Cilium, Flux, CRD) |
| `targetNamespace` | jeden zapis namespace zamiast powtarzania go w każdym pliku |
| `wait` | zadanie jest gotowe dopiero, gdy działają jego zasoby; bez tego `dependsOn` nie czekałby na działającą aplikację |

Jeśli aplikacja ma zaszyfrowane pliki `*.sops.yaml`, dochodzi:

```yaml
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

Jeśli komponent dodaje CRD i zasoby, które z nich korzystają, potrzebuje dwóch zadań: drugie
z `dependsOn` na pierwsze. Tak jest w Cilium: `cilium`, a potem `cilium-config`.

## `app/kustomization.yaml`

```yaml
---
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ./helmrelease.yaml
  - ./ocirepository.yaml
```

Składa pliki jednej aplikacji. Tu dopisuje się kolejne, np. `httproute.yaml` albo `secret.sops.yaml`.

## `app/helmrelease.yaml`

```yaml
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: demo
spec:
  chartRef:
    kind: OCIRepository
    name: demo
  interval: 1h
  values:
    replicaCount: 1
```

Opisuje instalację charta i jego ustawienia. W `values` są tylko wartości inne niż domyślne,
dzięki czemu widać, co zostało świadomie zmienione.

## Źródło charta

Źródło jest w osobnym pliku: `helmrelease.yaml` mówi, jak aplikacja jest ustawiona,
a plik źródła, skąd pochodzi i w jakiej wersji. Aktualizacja wersji zmienia tylko ten drugi.

### `app/ocirepository.yaml`

Domyślny wybór, gdy chart jest w rejestrze OCI, czyli w takim samym jak obrazy kontenerów.

```yaml
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: demo
spec:
  interval: 1h
  layerSelector:
    mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
    operation: copy
  ref:
    tag: 1.2.3
  url: oci://registry.example.com/charts/demo
```

`layerSelector` wybiera z artefaktu warstwę z chartem i przekazuje ją bez rozpakowywania,
bo w takiej postaci potrzebuje jej helm-controller.

### `app/helmrepository.yaml`

Tylko gdy projekt publikuje chart w klasycznym repozytorium HTTP.

```yaml
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: demo
spec:
  interval: 1h
  url: https://charts.example.com
```

`HelmRepository` wskazuje całe repozytorium, a nie jeden chart, więc nazwa i wersja są wtedy
w `helmrelease.yaml`. Zamiast `chartRef`:

```yaml
spec:
  chart:
    spec:
      chart: demo
      version: 1.2.3
      sourceRef:
        kind: HelmRepository
        name: demo
```

## Bootstrap

Cilium i Flux muszą działać, zanim Flux zacznie czytać repo, dlatego pierwszy raz instaluje je
`bootstrap/helmfile.yaml`. Ustawienia bierze z `helmrelease.yaml`, więc nie są powtórzone.
Wersja jest zapisana w dwóch miejscach: w `helmfile.yaml` i w `ocirepository.yaml`. Muszą być takie same, sprawdza to
`just check`.

## Nowa aplikacja krok po kroku

1. Skopiować układ katalogów i zmienić nazwy.
2. Dopisać `ks.yaml` do `kustomization.yaml` namespace'u.
3. Zaszyfrować sekrety: `sops encrypt -i <plik>.sops.yaml`.
4. Uruchomić `just check`.
5. Commit i push. Resztę robi Flux; postęp pokazuje `flux get kustomizations`.
