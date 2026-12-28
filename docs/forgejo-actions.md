# Forgejo Actions jako punkt odniesienia

Pull requesty sprawdza Tekton. Forgejo Actions działa obok tylko po to, żeby porównać oba systemy
na tej samej pracy: te same skrypty, obrazy i zasoby.

| Praca | Tekton | Forgejo Actions |
|---|---|---|
| `just check` | PR do `main`, push na `bench/tekton-check/<nazwa>` | push na `bench/actions-check/<nazwa>` |
| `scripts/build-cpython.sh` | push na `bench/tekton/<nazwa>` | push na `bench/actions/<nazwa>` |

Workflow leżą w [`.forgejo/workflows/`](../.forgejo/workflows/). Każda wypchnięta gałąź to jedno uruchomienie.
Całą serię uruchamia skrypt opisany w [pomiarach](pomiary.md).

## Jak działa runner

```
push → Forgejo → runner (odpytuje Forgejo) → wtyczka → Job w Kubernetesie → wynik w Forgejo
```

Runner nie potrzebuje webhooka: sam pyta Forgejo o zadania. Etykieta z `runs-on` (`mise` albo `gcc`) wybiera
plik `podspec-*.yaml`, czyli obraz i zasoby poda.

## Dlaczego wtyczka, a nie Docker w podzie

| | Docker w podzie (DinD) | Wtyczka `k8s` |
|---|---|---|
| Gdzie działa zadanie | kontener wewnątrz poda runnera | osobny pod |
| Uprawnienia | kontener `privileged` | zwykły pod |
| Kolejka i limity | w runnerze, scheduler widzi jeden pod | w schedulerze, jak w Tektonie |
| Wsparcie | przykład w repo runnera | osobny projekt, w praktyce jedna osoba |

Porównanie z Tektonem ma sens tylko wtedy, gdy oba systemy tworzą pody i czekają w tej samej kolejce.
Kosztem jest zależność od małego projektu, dlatego obrazy runnera i wtyczki są przypięte po digeście.

Obie strony nie są identyczne: w Tektonie każdy krok to osobny kontener, a tu wszystkie kroki działają w jednym.

## Pliki

```
kubernetes/platform/forgejo-runner/forgejo-runner/app/
├── helmrelease.yaml      runner, wtyczka, etykiety i podspeci
├── ocirepository.yaml    chart wtyczki
└── secret.sops.yaml      uuid i token runnera
```

Zadania mają osobny namespace i nie dostają tokenu do API Kubernetesa.

## Rejestracja

Raz, przed wdrożeniem. Runner widzi tylko to repo, a token nie trafia do argumentów polecenia:

```
sops decrypt kubernetes/platform/forgejo-runner/forgejo-runner/app/secret.sops.yaml |
  yq '.stringData.token' | tr -d '\n' |
  kubectl -n forgejo exec -i deploy/forgejo -c forgejo -- \
    forgejo forgejo-cli actions register --secret-stdin --name inz-platform --scope vrozaksen/inz-platform
```

Polecenie wypisuje UUID. Forgejo wylicza go z pierwszych 16 znaków tokenu, więc musi się zgadzać z tym w sekrecie.

Runner czyta konfigurację tylko przy starcie. Po jej zmianie: `kubectl -n forgejo-runner rollout restart deploy/forgejo-runner`.
