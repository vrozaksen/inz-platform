# Pomiary Tektona i Forgejo Actions

[`scripts/bench.sh`](../scripts/bench.sh) uruchamia tę samą pracę na zmianę w obu systemach
i zapisuje każde uruchomienie jako wiersz CSV.

```
scripts/bench.sh run cpython 10 <katalog>
scripts/bench.sh run check 10 <katalog>
scripts/bench.sh summary <katalog>/<seria>/runs.csv
```

Praca `cpython` to długa kompilacja, która zajmuje 4 rdzenie. Praca `check` jest krótka, więc widać w niej
głównie narzut systemu CI.

## Przebieg serii

1. Skrypt sprawdza, czy nic innego nie działa, czy zegary się zgadzają i czy Prometheus ma dane.
2. Przez 5 minut mierzy zużycie procesora bez żadnych uruchomień.
3. Wypycha gałąź `bench/...` z bieżącym `main`, czeka na wynik i robi 35 s przerwy, żeby Prometheus odczytał
   końcowe wartości. Potem to samo w drugim systemie.
4. W każdej rundzie zmienia się kolejność systemów. Runda 0 to rozgrzewka i nie wchodzi do podsumowania.
5. Na końcu usuwa gałęzie i liczy medianę, minimum i maksimum z udanych uruchomień.

W czasie serii nie należy scalać PR-ów ani używać klastra do niczego innego.

## Kolumny

Czasy są w sekundach od początku `git push` i pochodzą z jednego zegara, komputera ze skryptem.

| Kolumna | Znaczenie |
|---|---|
| `push_s` | koniec `git push` |
| `pod_created_s`, `pod_running_s` | pod powstał, pod działa |
| `pod_done_s` | koniec pracy: w Tektonie pod ma stan `Succeeded` lub `Failed`, w Actions wtyczka zaczyna go usuwać. W Tektonie bywa później niż `total_s`, bo Tekton patrzy na kroki, a stan poda zmienia się po nich |
| `total_s` | wynik widoczny w Forgejo jako status commita, tak samo dla obu systemów |
| `download_s` ... `test_s` | fazy kompilacji, które podaje `scripts/build-cpython.sh` |
| `overhead_s` | `total_s` minus suma faz, czyli wszystko poza samą kompilacją |
| `mem_peak_mib`, `cpu_job_s` | szczyt pamięci i sekundy procesora kontenera z pracą, według liczników jądra ([`scripts/usage.sh`](../scripts/usage.sh)) |
| `cpu_run_s` | sekundy procesora całego węzła w czasie uruchomienia, po odjęciu zużycia bez uruchomień |
| `cpu_ci_s` | sekundy procesora samego systemu CI: kontrolery Tektona albo runner |

Obok CSV zostają surowe dane: zdarzenia podów (`.pods`), logi (`.log`) oraz wersje i commit (`info.txt`).

## Ograniczenia

- Status commita jest odpytywany co pół sekundy, więc `total_s` ma dokładność około 0,5 s.
- Czas pobierania kodu CPythona zależy od sieci i potrafi zmienić `total_s` o kilkanaście sekund.
  Systemy lepiej porównywać po `overhead_s`, który go nie zawiera.
- `mem_peak_mib` obejmuje też pliki trzymane przez jądro w pamięci podręcznej, więc jest wyższy niż pamięć samych
  procesów. Wartości z Prometheusa się tu nie nadają: odczyt co 10 s mija krótkie szczyty.
- `cpu_run_s` obejmuje wszystko, co działa na węźle. Dla `check` różnica jest bliska wahaniom tła
  i nie nadaje się do porównania.
- `cpu_ci_s` nie zawiera pracy Forgejo, które obsługuje oba systemy, a w Actions dodatkowo kolejkę i logi.
- W Tektonie każdy krok to osobny kontener, w Actions wszystkie działają w jednym. Dlatego `mem_peak_mib`
  i `cpu_job_s` w Actions obejmują też klonowanie repo, a w Tektonie nie.
- Wyniki dotyczą jednego węzła i pojedynczych uruchomień, nie wielu naraz.
