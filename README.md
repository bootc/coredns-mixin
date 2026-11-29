# Prometheus Monitoring Mixin for CoreDNS

[![CI](https://github.com/bootc/coredns-mixin/actions/workflows/ci.yml/badge.svg)](https://github.com/bootc/coredns-mixin/actions/workflows/ci.yml)

A set of Grafana dashboards & Prometheus alerts for CoreDNS.

This is a continuation of
[povilasv/coredns-mixin](https://github.com/povilasv/coredns-mixin), created by
Povilas Versockas, which has had no commits since April 2023. Thanks to Povilas
and to everyone who contributed there. Changes since then:

* Alerts and dashboard use the forward plugin metrics of CoreDNS 1.11+, with a
  switch for older versions.
* Dashboard queries use `$__rate_interval`, from
  [povilasv/coredns-mixin#12](https://github.com/povilasv/coredns-mixin/pull/12)
  by Ryan J. Geyer.
* Multi-cluster support, based on
  [povilasv/coredns-mixin#16](https://github.com/povilasv/coredns-mixin/pull/16)
  by daper.
* The dashboard is built with grafonnet, replacing the archived grafonnet-lib,
  and uses time series and stat panels instead of the deprecated graph and
  singlestat panels.
* A [runbook](runbook.md) for every alert, and a lower default threshold for
  `CoreDNSForwardLatencyHigh` so that it can fire.
* Tests that cover every alert, and CI on GitHub Actions.

## How to use

This mixin is designed to be vendored into the repo with your infrastructure config.
To do this, use [jsonnet-bundler](https://github.com/jsonnet-bundler/jsonnet-bundler):

```sh
jb install github.com/bootc/coredns-mixin@main
```

Then import it and set your configuration:

```jsonnet
(import 'github.com/bootc/coredns-mixin/mixin.libsonnet') + {
  _config+:: {
    corednsSelector: 'job="coredns"',
  },
}
```

The mixin provides `prometheusAlerts` and `grafanaDashboards`. The settings
are in [config.libsonnet](config.libsonnet) and at the top of each file in
[alerts/](alerts/).

## CoreDNS versions

CoreDNS 1.11 moved the *forward* plugin's request and health-check metrics to
shared `coredns_proxy_*` names, told apart by a `proxy_name` label. The mixin
queries these names by default:

| CoreDNS < 1.11 | CoreDNS 1.11+ |
| --- | --- |
| `coredns_forward_request_duration_seconds` | `coredns_proxy_request_duration_seconds{proxy_name="forward"}` |
| `coredns_forward_responses_total` | `coredns_proxy_request_duration_seconds_count{proxy_name="forward"}` |
| `coredns_forward_requests_total` | `coredns_proxy_request_duration_seconds_count{proxy_name="forward"}` |
| `coredns_forward_healthcheck_failures_total` | `coredns_proxy_healthcheck_failures_total{proxy_name="forward"}` |

`coredns_forward_healthcheck_broken_total` kept its name.

For CoreDNS older than 1.11, set `corednsLegacyForwardMetrics` to restore the
old names:

```jsonnet
(import 'github.com/bootc/coredns-mixin/mixin.libsonnet') + {
  _config+:: {
    corednsLegacyForwardMetrics: true,
  },
}
```

`corednsForwardProxyName` (default `'forward'`) sets the `proxy_name` value
the alerts and dashboard filter on.

## Grafana versions

The dashboard is built with [grafonnet](https://github.com/grafana/grafonnet)
from the Grafana 10.4 schema, using time series and stat panels, and targets
Grafana 10.4 or later.

Queries use `$__rate_interval` as the `rate()` range. To use a fixed range
instead, set `grafanaIntervalVar`, for example to `'5m'`.

## Multiple clusters

If one Prometheus holds metrics from several clusters, told apart by a label,
set `showMultiCluster: true` (and `clusterLabel` if the label isn't
`cluster`). The dashboard gains a cluster selector, and `CoreDNSDown` fires per
cluster rather than only when CoreDNS is down everywhere. It fires for a
cluster that had a CoreDNS target in the last hour but has none up now. A
cluster whose targets disappear entirely stops alerting after that hour.
The other alerts keep the cluster label in either mode.

## Generate config files

You can generate the alerts and dashboards yourself. First install
[jsonnet](https://github.com/google/go-jsonnet) (which includes `jsonnetfmt`),
[jsonnet-bundler](https://github.com/jsonnet-bundler/jsonnet-bundler) and
`promtool` (part of [Prometheus](https://prometheus.io/download/)). For
example:

```sh
brew install jsonnet jsonnet-bundler prometheus
```

Then, grab the mixin and its dependencies:

```sh
git clone https://github.com/bootc/coredns-mixin
cd coredns-mixin
jb install
```

Finally, build the mixin:

```sh
make prometheus_alerts.yaml
make dashboards_out
```

`make lint test` checks the formatting, validates the rules and runs the
alert tests.

The `prometheus_alerts.yaml` file then needs to be passed to your Prometheus
server, and the files in `dashboards_out` need to be imported into your Grafana
server. The exact details depend on how you deploy your monitoring stack.

## Background

* Each alert links to its section of the [runbook](runbook.md).
* For more information about monitoring mixins, see the
  [Monitoring Mixins](https://monitoring.mixins.dev/) project.
* CoreDNS [*metrics* plugin](https://coredns.io/plugins/metrics/) and
  [*forward* plugin](https://coredns.io/plugins/forward/#metrics) docs, which
  list the metrics.
