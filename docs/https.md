# HTTPS

Platforma ma jeden certyfikat Let's Encrypt dla `*.inz.vzkn.eu`. Odnawia go cert-manager.
Ruch z Gatewaya do podów nie jest szyfrowany, poza Kanidmem ([opis](logowanie.md)).

```
Certificate → cert-manager → wtyczka OVH → rekord TXT w strefie vzkn.eu
            → Let's Encrypt sprawdza rekord → certyfikat w Secrecie → Gateway
```

- **Dlaczego przez DNS:** platforma nie jest dostępna z internetu, więc Let's Encrypt nie może sprawdzić jej po HTTP.
  Certyfikat z gwiazdką też wymaga sprawdzenia przez DNS.
- **Dlaczego jeden certyfikat:** nowa aplikacja dodaje tylko swoją trasę (`HTTPRoute`). Nazwy aplikacji nie trafiają
  też do publicznego rejestru wydanych certyfikatów.
- **Dlaczego publiczny resolver:** router w sieci lokalnej sam odpowiada na nazwy `inz.vzkn.eu`, więc cert-manager
  sprawdza rekord TXT u zewnętrznego dostawcy.

- **Gateway:** port 443 obsługuje aplikacje, a port 80 tylko przekierowuje na HTTPS. Trasy z innych
  namespace'ów są przyjmowane tylko na 443, więc aplikacji nie da się przypadkiem wystawić bez szyfrowania.

## Pliki

```
kubernetes/core/cert-manager/
├── cert-manager/     cert-manager i jego typy zasobów
├── webhook-ovh/      wtyczka OVH, ClusterIssuer `letsencrypt` i klucz do API
└── certificate/      certyfikat `*.inz.vzkn.eu` w namespace kube-system, obok Gatewaya
```

## Klucz do API OVH

Tworzy się go na <https://eu.api.ovh.com/createToken/>, z prawami tylko do jednej strefy:

| Metoda | Ścieżka |
|---|---|
| GET | `/domain/zone/vzkn.eu/*` |
| POST | `/domain/zone/vzkn.eu/*` |
| PUT | `/domain/zone/vzkn.eu/*` |
| DELETE | `/domain/zone/vzkn.eu/*` |

Trzy wartości wpisuje się do zaszyfrowanego pliku:

```
sops edit kubernetes/core/cert-manager/webhook-ovh/app/secret.sops.yaml
```

OVH nie pozwala ograniczyć klucza do samej poddomeny, więc daje on dostęp do całej strefy. Dlatego lepiej nadać mu
termin ważności. Po tym terminie wydany certyfikat dalej działa, ale cert-manager go nie odnowi, dopóki w pliku
nie będzie nowego klucza.

## Sprawdzenie

```
kubectl get clusterissuer letsencrypt
kubectl -n kube-system get certificate,challenge
```
