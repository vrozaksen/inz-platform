# Pipeline'y w Tektonie

Opisuje, z czego składa się pipeline, co go uruchamia i jak dodać nowy.
Przykładem jest [`.tekton/check.yaml`](../.tekton/check.yaml), który sprawdza każdy pull request w tym repo.

## Od zmiany do wdrożenia

```
gałąź i PR w Forgejo → webhook → Pipelines as Code → PipelineRun → wynik w PR
scalenie do main → mirror na GitHubie → Flux → klaster
```

Sprawdzenie odbywa się przed scaleniem, a Flux wdraża tylko `main`, więc błędny PR nie trafia do klastra.
Flux czyta repo z GitHuba, a nie z Forgejo, bo GitHub działa poza klastrem i klaster można z niego odtworzyć.

## Pojęcia

| Zasób | Czym jest |
|---|---|
| `Task` | lista kroków wykonywanych po kolei w jednym podzie |
| krok (`step`) | jeden kontener: obraz i skrypt |
| `Pipeline` | lista zadań; domyślnie działają równolegle, kolejność ustala `runAfter` |
| `TaskRun`, `PipelineRun` | pojedyncze uruchomienie z konkretnymi parametrami |
| `Repository` | zasób Pipelines as Code: które repo w Forgejo obsługuje i jakim tokenem |

`Task` i `Pipeline` to definicje, a `TaskRun` i `PipelineRun` to ich uruchomienia.

## Kto za co odpowiada

| Składnik | Rola |
|---|---|
| Tekton Operator | instaluje i aktualizuje pozostałe według zasobu `TektonConfig` |
| Tekton Pipelines | uruchamia zadania jako pody |
| Pipelines as Code | odbiera webhook, czyta `.tekton/` z gałęzi PR, tworzy `PipelineRun` i odsyła wynik |
| Tekton Dashboard | podgląd uruchomień i logów, tylko do odczytu |
| Tekton Results | archiwum uruchomień i logów, zostaje po usunięciu ich z klastra |

## Gdzie są pliki

```
.tekton/                          pipeline'y tego repo
tasks/                            wspólne kroki, publikowane w rejestrze
kubernetes/platform/
├── tekton/                       instalacja Tektona
│   ├── tekton-operator/
│   └── tekton-config/            TektonConfig: składniki i ustawienia
└── ci/                           namespace, w którym działają pipeline'y
    └── inz-platform/app/
        ├── networkpolicy.yaml    dokąd pipeline może się połączyć
        ├── repository.yaml       połączenie z repo w Forgejo
        ├── registry.sops.yaml    token do rejestru obrazów
        ├── secret.sops.yaml      token Forgejo i sekret webhooka
        └── serviceaccount.yaml   token do rejestru dla Tekton Chains
```

Definicja pipeline'u leży w `.tekton/`, a nie w `kubernetes/`: nie wdraża jej Flux, tylko czyta Pipelines as Code
w wersji z danego PR. Zmianę pipeline'u można więc sprawdzić w tym samym PR, w którym powstaje.

Uruchomienia mają osobny namespace `ci`, więc nie mogą zamontować sekretów z innych namespace'ów, np. hasła
admina Forgejo. Mogą za to użyć sekretów z `ci`, w tym tokenu do Forgejo. Dlatego token należy do osobnego konta
`tekton`, które ma dostęp tylko do tego repo.

Pipeline uruchamia kod z PR, zanim ktokolwiek go przejrzy. Dlatego `networkpolicy.yaml` wypuszcza pody z `ci` tylko
do internetu i do Forgejo. Sieć lokalna, API klastra i pozostałe aplikacje są dla nich niedostępne, także przez
publiczne adresy `*.inz.vzkn.eu`.

## Szablon pipeline'u

```yaml
---
# .tekton/demo.yaml
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  name: demo
  annotations:
    pipelinesascode.tekton.dev/on-event: "[pull_request]"
    pipelinesascode.tekton.dev/on-target-branch: "[main]"
spec:
  timeouts:
    pipeline: 10m
  pipelineSpec:
    tasks:
      - name: demo
        taskSpec:
          steps:
            - name: hello
              image: docker.io/library/alpine:3.22
              script: |
                #!/bin/sh
                set -eu
                echo "commit {{ revision }}"
```

| Pole | Po co |
|---|---|
| `on-event`, `on-target-branch` | kiedy uruchomić; bez dopasowania plik jest pomijany |
| `{{ revision }}`, `{{ repo_url }}` | wartości, które Pipelines as Code wstawia przed utworzeniem `PipelineRun` |
| `$(params.nazwa)` | parametr, który podstawia sam Tekton |
| `timeouts` | zawieszony pipeline nie zajmuje węzła bez końca |
| `image` z konkretną wersją | ten sam wynik przy każdym uruchomieniu |

Parametry trafiają do skryptu przez zmienne środowiskowe (`env`), a nie wprost do jego treści.
Wartość z zewnątrz, np. nazwa gałęzi, nie zostanie wtedy wykonana jako polecenie.

## Wspólne pliki

- **Kroki jednego zadania** działają w jednym podzie. Wystarczy wolumen `emptyDir`, który znika razem z podem.
  Tak działa `check`: pierwszy krok klonuje repo, drugi je sprawdza.
- **Różne zadania** to różne pody. Potrzebują `workspace` z wolumenem PVC, czyli miejsca na dysku węzła.

Podział na zadania ma sens, gdy mają działać równolegle albo potrzebują innych zasobów.
Każde dodatkowe zadanie to kolejny pod do uruchomienia.

## Wspólne kroki

Katalog [`tasks/`](../tasks/) zawiera kroki, z których może korzystać wiele pipeline'ów, także z innych repo.
Po scaleniu zmiany [`.tekton/publish-tasks.yaml`](../.tekton/publish-tasks.yaml) zapisuje go w rejestrze Forgejo
jako Tekton Bundle, czyli obraz OCI, w którym zamiast programów są definicje. Pipeline wskazuje krok
po adresie paczki:

```yaml
steps:
  - name: clone
    ref:
      resolver: bundles
      params:
        - name: bundle
          value: git.inz.vzkn.eu/tekton/tasks:<commit>@sha256:<digest>
        - name: kind
          value: stepaction
        - name: name
          value: git-clone
    params:
      - name: url
        value: $(params.url)
      - name: revision
        value: $(params.revision)
```

- **Digest:** zmiana w `tasks/` nie wpływa na istniejące pipeline'y, dopóki ktoś nie wpisze im nowego digestu.
  Dlatego zmiana kroku i przejście na nią to dwa osobne PR.
- **Podpis:** Chains podpisuje paczkę tak jak obraz. Tekton tego podpisu nie sprawdza, a Kyverno widzi tylko obrazy
  podów, więc przed podmianą chroni digest. Podpis można sprawdzić ręcznie:
  `cosign verify --key cosign.pub --rekor-threshold=0 git.inz.vzkn.eu/tekton/tasks@sha256:<digest>`.
- **Kto nie używa wspólnego kroku:** `check` i `publish-tasks`, bo muszą działać także wtedy, gdy paczka jest
  uszkodzona, oraz `build-cpython`, żeby pomiary dało się powtórzyć w tych samych warunkach.

## Pipeline do pomiarów

[`.tekton/build-cpython.yaml`](../.tekton/build-cpython.yaml) kompiluje CPythona i mocno obciąża procesor,
w przeciwieństwie do krótkiego `check`. Uruchamia go push na gałąź `bench/tekton/<nazwa>`, a każda gałąź to jedno
uruchomienie:

```
git push origin main:refs/heads/bench/tekton/1
```

- Cała praca jest w [`scripts/build-cpython.sh`](../scripts/build-cpython.sh), nie w pipelinie. Ten sam skrypt
  może uruchomić inny system CI, więc porównanie dotyczy systemów, a nie różnic w poleceniach.
- Wersja CPythona, jej suma kontrolna i obraz są stałe. Skrypt podaje czas każdej fazy osobno, dzięki czemu
  pobieranie z sieci da się oddzielić od kompilacji.
- `requests` równe `limits` dają każdemu uruchomieniu te same 4 rdzenie. Na węźle mieszczą się dwa naraz,
  kolejne czekają jako `Pending`, więc widać też zachowanie kolejki.
- Serię uruchomień w obu systemach i zapis wyników robi skrypt opisany w [pomiarach](pomiary.md).

## Budowanie obrazu

[`.tekton/build-tools.yaml`](../.tekton/build-tools.yaml) buduje obraz z narzędziami do `just check`
z pliku [`images/tools/Containerfile`](../images/tools/Containerfile). Wersje narzędzi bierze z `.mise.toml`.

| Zdarzenie | Co się dzieje |
|---|---|
| PR, który zmienia obraz lub `.mise.toml` | obraz jest budowany i skanowany, ale nie wypychany |
| scalenie takiej zmiany do `main` | to samo, a potem obraz trafia do rejestru w Forgejo jako `git.inz.vzkn.eu/tekton/tools:<commit>` |

Kroki działają kolejno w jednym podzie i przekazują sobie obraz przez wspólny katalog:

```
clone → build (kaniko) → sbom (Syft) → scan (Trivy) → publish (ORAS, tylko main)
```

- **Skan przed publikacją:** obraz, który nie przejdzie skanu, w ogóle nie trafia do rejestru.
- **Co zatrzymuje pipeline:** krytyczna podatność, na którą jest już poprawka. Pozostałe poważne skan tylko wypisuje,
  bo większość siedzi w cudzych programach i nie da się ich naprawić po tej stronie.
- **Wyjątki:** [`images/tools/.trivyignore.yaml`](../images/tools/.trivyignore.yaml). Każdy ma powód i datę końca,
  po której znowu zatrzyma pipeline.
- **SBOM:** lista składników obrazu w formacie CycloneDX, dołączona w rejestrze do digestu obrazu.
  Pokazuje ją `oras discover git.inz.vzkn.eu/tekton/tools:<commit>`.
- **Po co własny obraz:** bez niego każde sprawdzenie PR pobiera kilkanaście narzędzi i weryfikuje ich podpisy.
  Gdy serwer podpisów nie odpowiada, sprawdzenie kończy się błędem. Tu weryfikacja odbywa się raz, przy budowie.
- **Gdzie jest używany:** w [`.tekton/check.yaml`](../.tekton/check.yaml) i w podzie `mise` Forgejo runnera,
  przypięty po digeście. Po zmianie `.mise.toml` sprawdzenia nadal działają, bo `mise install` dociąga brakujące
  wersje. Nowy digest wpisuje w te miejsca osobny pipeline ([niżej](#nowa-wersja-obrazu)).
- **Dlaczego kaniko:** buduje obraz wewnątrz zwykłego kontenera. Buildah potrzebuje przestrzeni nazw użytkownika
  albo poda `privileged`, a Talos domyślnie blokuje jedno i drugie. Oryginalne kaniko od Google jest porzucone,
  używany jest utrzymywany fork `osscontainertools/kaniko`, przypięty po digeście.
- **Wynik `IMAGES`:** nazwa obrazu z digestem, tylko po publikacji. Po tej nazwie Tekton Chains rozpozna, co podpisać.
- **Dostęp:** token dostaje tylko krok `publish`. Secret `inz-platform-registry` (`registry.sops.yaml`) z tokenem konta `tekton`, które może wypychać tylko do własnych pakietów.

## Podpis i pochodzenie obrazu

Tekton Chains obserwuje zakończone przebiegi. Gdy zadanie poda wynik `IMAGES`, Chains robi dwie rzeczy i zapisuje je
w rejestrze obok obrazu:

| Co | Do czego służy |
|---|---|
| podpis Cosign | obraz wyszedł z tej platformy i nikt go potem nie zmienił |
| poświadczenie SLSA v1.0 | z jakiego repo i commita, jakim pipeline'em i kiedy powstał |

```sh
IMAGE=git.inz.vzkn.eu/tekton/tools:<commit>
cosign verify --key cosign.pub --rekor-threshold=0 "$IMAGE"
cosign verify-attestation --key cosign.pub --rekor-threshold=0 --type slsaprovenance1 "$IMAGE"
```

- **Klucze:** publiczny leży w [`cosign.pub`](../cosign.pub), prywatny jest zaszyfrowany w `signing-secrets.sops.yaml`.
  Pipeline'y go nie dostają, używa go tylko kontroler Chains.
- **Bez publicznego dziennika:** Cosign domyślnie szuka wpisu w Rekorze. Platforma działa w sieci lokalnej
  i niczego tam nie wysyła, stąd `--rekor-threshold=0`.
- **Dostęp do rejestru:** Chains bierze token z ServiceAccount `default` w namespace `ci`. Tekton normalnie wkłada taki
  token także do każdego kroku, dlatego jest to wyłączone (`disable-creds-init`).
- **Granica zaufania:** podpis mówi, że obraz powstał w tej platformie, a nie że jest bezpieczny. Definicja pipeline'u
  pochodzi z gałęzi PR, więc kto może uruchomić pipeline z własnej gałęzi, może też wytworzyć podpisany obraz.

## Nowa wersja obrazu

[`.tekton/bump-tools.yaml`](../.tekton/bump-tools.yaml) wpisuje do repo digest świeżo zbudowanego obrazu.
Człowiek tylko scala gotowy PR:

```
scalenie zmiany w .mise.toml → build-tools → podpis (Chains) → PR z nowym digestem → check → scalenie → Flux
```

- **Osobny pipeline, a nie krok w `build-tools`:** Chains zapisuje pochodzenie dopiero po zakończeniu całego przebiegu.
  `bump-tools` rusza od tego samego zdarzenia i co 10 s sprawdza w rejestrze, czy obraz ma już podpis i pochodzenie.
  Kończy się błędem, gdy budowanie się nie uda albo podpisu nie ma po 18 minutach.
- **`check` w tym PR to próba nowego obrazu:** Pipelines as Code czyta `.tekton/check.yaml` z gałęzi PR, więc sprawdzenie
  działa już w nowym obrazie, a Kyverno wcześniej sprawdza jego podpis.
- **Wdrożenie:** po scaleniu Flux zmienia konfigurację Forgejo runnera. Nowe pipeline'y biorą obraz prosto z repo.
- **Dlaczego scala człowiek:** Flux wdraża wszystko, co jest na `main`. Pipeline z prawem scalania mógłby wdrożyć zmianę,
  której nikt nie widział.
- **Dostęp:** token konta `tekton` dostaje tylko krok `propose`. Commit nie jest podpisany kluczem GPG.
- **Skrypt:** cała praca jest w [`scripts/bump-tools.sh`](../scripts/bump-tools.sh), więc można ją sprawdzić bez klastra.
- **Gdy `main` zmieni się przed scaleniem:** Forgejo zablokuje nieaktualny PR. Gałąź trzeba
  wtedy przenieść na nowy `main` (`git rebase`).

## Sprawdzanie podpisu przed uruchomieniem

Sam podpis niczego nie blokuje, ktoś musi go sprawdzić. Robi to Kyverno, zanim pod powstanie. Reguła jest
w [`verify-platform-images.yaml`](../kubernetes/core/kyverno/policies/app/verify-platform-images.yaml)
i dla każdego obrazu z `git.inz.vzkn.eu` wymaga dwóch rzeczy:

1. podpisu kluczem platformy,
2. poświadczenia SLSA, w którym źródłem jest to repo.

- **Tryb:** `Deny`, czyli pod nie powstanie. Tak samo, gdy Kyverno albo rejestr nie odpowiada (`failurePolicy: Fail`).
- **Nowa wersja reguły:** większą zmianę najpierw wdrożyć z `Warn` i `failurePolicy: Ignore`, wtedy pod powstaje,
  a API server tylko ostrzega. `check` sam działa w obrazie z tego rejestru, więc błędna blokada zatrzyma też PR z poprawką.
- **Obrazy z zewnątrz:** nie są sprawdzane. API server pyta Kyverno tylko o pody z obrazem platformy, więc awaria
  Kyverno nie zatrzyma reszty klastra.
- **Format podpisu:** Chains zapisuje podpis i poświadczenie jako `sigstore-bundle`. W starszym formacie Kyverno 1.20
  żąda od poświadczenia wpisu w Rekorze, także gdy reguła mówi, żeby go pominąć.

Sprawdzenie bez tworzenia poda:

```sh
kubectl run test --image=git.inz.vzkn.eu/tekton/tools:<commit> --dry-run=server
```

### Gdy reguła zablokuje `check`

Poprawka nie przejdzie wtedy przez PR, bo `check` nie wystartuje. Regułę trzeba na chwilę zdjąć ręcznie,
wstrzymując najpierw Fluxa, żeby jej nie przywrócił:

```sh
flux suspend kustomization kyverno-policies
kubectl delete imagevalidatingpolicy verify-platform-images
```

Gdy nie działa samo Kyverno, nikt nie posprząta po regule i API server dalej będzie na nie czekał.
Wtedy trzeba usunąć też webhooki, Kyverno odtworzy je po starcie:

```sh
kubectl delete validatingwebhookconfiguration kyverno-resource-validating-webhook-cfg
kubectl delete mutatingwebhookconfiguration kyverno-resource-mutating-webhook-cfg
```

Po scaleniu poprawki: `flux resume kustomization kyverno-policies`.

## Archiwum uruchomień

Co noc `pruner` zostawia w klastrze 50 ostatnich uruchomień, starsze usuwa razem z podami i logami. Tekton Results
zapisuje je wcześniej, zaraz po zakończeniu: dane uruchomienia w PostgreSQL, logi w plikach na wolumenie
`tekton-results-logs`.

```sh
just runs                   # lista: początek, nazwa, wynik, ścieżka logu
just runs <ścieżka logu>    # log wybranego uruchomienia
```

- **Podgląd:** Dashboard pokazuje tylko to, co jest jeszcze w klastrze. Archiwum udostępnia API, z którego korzysta
  `just runs`. API nie jest wystawione poza klaster, a dostęp daje krótkotrwały token konta `tekton-results-reader`.
- **Baza danych:** PostgreSQL uruchamia operator. Hasło losuje sam i trzyma w sekrecie `tekton-results-postgres`,
  dlatego nie ma go w repo. Operator nie pozwala zmienić rozmiaru wolumenu ani wersji bazy bez nadpisywania
  jego ustawień. Przy większej skali lepsza jest osobna baza (`is_external_db`).
- **Retencja:** raz w tygodniu z bazy znikają uruchomienia starsze niż 180 dni. Plików z logami retencja nie usuwa.
- **Bez kopii zapasowej:** baza i logi leżą na dysku węzła. Po jego awarii archiwum przepada, platforma działa dalej.
- **Certyfikat API:** operator wystawia go na rok i nie odnawia. Po tym czasie trzeba usunąć sekret i uruchomić
  Results ponownie:

```sh
kubectl -n tekton-pipelines delete secret tekton-results-tls
kubectl -n tekton-operator rollout restart deployment tekton-operator   # operator tworzy nowy sekret
kubectl -n tekton-pipelines rollout restart deployment tekton-results-api tekton-results-watcher
```

- **Wyłączenie Results:** operator usuwa wtedy sekret z hasłem, a wolumen bazy zostaje. Przed ponownym włączeniem
  trzeba usunąć PVC `postgredb-tekton-results-postgres-0`, inaczej nowe hasło nie będzie pasować do starej bazy.

## Nowe repo

1. W Forgejo dać kontu `tekton` prawo zapisu do repo.
2. Skopiować `kubernetes/platform/ci/inz-platform/`, zmienić nazwy i adres, dopisać `ks.yaml` do listy w `ci/kustomization.yaml`.
3. Zapisać token i losowy sekret webhooka w `secret.sops.yaml` i zaszyfrować plik: `sops encrypt -i <plik>`.
4. W Forgejo dodać webhook na `http://pipelines-as-code-controller.tekton-pipelines.svc.cluster.local:8080`
   z tym samym sekretem. Zdarzenia: push, pull request, komentarze.
5. Dodać pliki do `.tekton/` i otworzyć PR.

Forgejo domyślnie wysyła webhooki tylko na adresy publiczne, dlatego adres kontrolera jest dopisany
w `ALLOWED_HOST_LIST` w jego `helmrelease.yaml`.
