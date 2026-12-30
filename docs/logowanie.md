# Logowanie

Kanidm (`https://idm.inz.vzkn.eu`) trzyma konta użytkowników. Forgejo i Grafana logują przez niego, protokołem OpenID Connect.

```
przeglądarka → Forgejo albo Grafana → Kanidm (passkey) → z powrotem z jednorazowym kodem
                                                       → aplikacja wymienia kod na dane użytkownika
```

| Grupa | Forgejo | Grafana |
|---|---|---|
| `platform_admins` | logowanie | administrator |
| `platform_users` | logowanie | tylko odczyt |
| żadna z nich | brak dostępu | brak dostępu |

Uprawnienia w Forgejo nie zależą od grupy. Nadaje się je kontu w Forgejo.

- **Gdy Kanidm nie działa:** zostaje zwykłe logowanie hasłem w Forgejo i Grafanie. Żadna z tych aplikacji nie czeka
  na Kanidma przy starcie. Jeśli Forgejo wystartuje przed nim, pierwsza próba logowania przez Kanidma może się nie udać,
  druga działa.
- **Szyfrowanie do poda:** Kanidm nie działa bez TLS, więc Gateway łączy się z nim też po HTTPS (`BackendTLSPolicy`).
  Służy do tego osobny certyfikat, własny i ważny do grudnia 2036. Zna go tylko Gateway, przeglądarka widzi certyfikat
  Let's Encrypt. Dzięki temu nie trzeba restartować Kanidma przy każdym odnowieniu.
- **Nazwa jest stała:** passkey działa tylko dla `idm.inz.vzkn.eu`. Po zmianie nazwy trzeba by założyć wszystkie od nowa.

## Pliki

```
kubernetes/platform/kanidm/kanidm/app/
├── config/server.toml     ustawienia serwera
├── config/tls.crt         certyfikat na odcinku Gateway → Kanidm (klucz jest w secret.sops.yaml)
├── migrations/            grupy i aplikacje, które Kanidm tworzy przy starcie
├── statefulset.yaml       Kanidm z bazą SQLite na dysku węzła
└── backendtlspolicy.yaml  Gateway ufa tylko certyfikatowi z tls.crt
```

Pliki z `migrations/`, w których jest pole `class`, tylko tworzą wpisy. Kanidm nie przyjmie ich zmienionej wersji,
dlatego ustawienia aplikacji są w osobnym pliku. Błąd w migracji nie zatrzymuje serwera, widać go tylko w logach:

```sh
kubectl -n kanidm logs kanidm-0 | grep -i 'failed to apply'
```

## Czego nie ma w repo

Kanidm nie pozwala zapisać haseł, passkeyów i sekretów aplikacji w plikach. Źródło logowania w Forgejo też jest dodane
ręcznie. Chart potrafi je utworzyć, ale robi to przed każdym startem i kończy się błędem, gdy Kanidm nie odpowiada,
więc jego awaria zatrzymałaby też Forgejo.

## Pierwsze uruchomienie

Najpierw wdraża się samego Kanidma, a logowanie w Grafanie dopiero po kroku 3, bo wymaga sekretu.

Klient Kanidma, w tej samej wersji co serwer:

```sh
alias kanidm='podman run --rm -it -e KANIDM_URL=https://idm.inz.vzkn.eu -v kanidm-cli:/root docker.io/kanidm/tools:1.12.4 kanidm'
```

1. Hasło administratora kont. Polecenie wypisuje nowe hasło i można je powtórzyć w każdej chwili:

   ```sh
   kubectl -n kanidm exec kanidm-0 -- kanidmd recover-account idm_admin
   kanidm login -D idm_admin
   ```

2. Konto osoby. Ostatnie polecenie daje link ważny godzinę, pod którym ta osoba dodaje passkey:

   ```sh
   kanidm person create <login> "<imię i nazwisko>" -D idm_admin
   kanidm person update <login> --mail <e-mail> -D idm_admin
   kanidm group add-members platform_admins <login> -D idm_admin
   kanidm person credential create-reset-token <login> -D idm_admin
   ```

3. Grafana. Sekret z pierwszego polecenia wpisuje się w miejsce `replace-me`:

   ```sh
   kanidm system oauth2 show-basic-secret grafana -D idm_admin
   sops edit kubernetes/platform/observability/kube-prometheus-stack/app/grafana-oauth.sops.yaml
   ```

4. Forgejo. Sekret pokazuje `kanidm system oauth2 show-basic-secret forgejo -D idm_admin`. W administracji Forgejo
   trzeba dodać źródło uwierzytelniania:

   | Pole | Wartość |
   |---|---|
   | Typ | OAuth2 |
   | Nazwa | `kanidm` (jest częścią adresu powrotu) |
   | Dostawca | OpenID Connect |
   | Client ID | `forgejo` |
   | Adres discovery | `https://idm.inz.vzkn.eu/oauth2/openid/forgejo/.well-known/openid-configuration` |
   | Dodatkowe zakresy | `email profile` |

5. Pierwsze logowanie do Forgejo przez Kanidma pyta, z którym kontem je połączyć. Trzeba podać login i hasło
   istniejącego konta. Nowe konto nie powstanie, bo rejestracja jest wyłączona.

## Kopia zapasowa

Kanidm codziennie zapisuje kopię bazy w `/data/backups` i trzyma siedem ostatnich. Leżą na tym samym dysku co baza,
więc chronią przed uszkodzeniem bazy, ale nie przed awarią dysku. Wtedy trzeba przejść pierwsze uruchomienie od nowa.
