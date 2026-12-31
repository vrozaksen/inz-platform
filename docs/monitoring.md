# Monitoring

Prometheus zbiera metryki co 15 sekund, a Grafana pokazuje je na `https://grafana.inz.vzkn.eu`.

| Skąd | Co |
|---|---|
| node-exporter | CPU, pamięć, dysk i sieć całego węzła |
| kubelet (cAdvisor), co 10 s | CPU i pamięć każdego poda i kontenera |
| kube-state-metrics | stan obiektów: pody, limity, restarty |
| kontroler Tektona | liczba i czas trwania pipeline'ów |

Wszystko jest w [`helmrelease.yaml`](../kubernetes/platform/observability/kube-prometheus-stack/app/helmrelease.yaml),
z jednego chartu `kube-prometheus-stack`.

- **Bez Alertmanagera:** nikt nie pełni dyżuru przy tej platformie. Reguły alertów są, widać je w Prometheusie i Grafanie.
- **Dane:** 120 dni albo 15 GB na dysku węzła, bez kopii zapasowej. Wyniki pomiarów trzeba eksportować.
- **Grafana bez dysku:** dashboardy pochodzą z ConfigMap. Zmiany zrobione w przeglądarce znikną po restarcie.
- **Brakujące metryki:** etcd, scheduler i controller-manager w Talosie udostępniają je tylko lokalnie na węźle,
  a kube-proxy nie ma, bo zastępuje go Cilium.
- **Dokładność:** pod, który działa kilka sekund, może mieć jeden odczyt albo żadnego. Do pomiaru czasu służą
  znaczniki czasu z Tektona i Forgejo, a nie metryki.

## Logowanie

Do Grafany loguje się przez Kanidma ([opis](logowanie.md)). Konto awaryjne działa też bez niego, a jego użytkownik
i hasło są w zaszyfrowanym pliku:

```sh
sops decrypt kubernetes/platform/observability/kube-prometheus-stack/app/secret.sops.yaml
```

Prometheus nie ma logowania, dlatego nie jest wystawiony przez Gateway. Dostęp na czas pracy:

```sh
kubectl -n observability port-forward svc/kube-prometheus-stack-prometheus 9090
```
