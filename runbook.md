# CoreDNS mixin runbook

One section per alert, linked from each alert's `runbook_url` annotation.

The queries below use `job="kube-dns"`, the mixin's default `corednsSelector`.
Use your own selector instead. In multi-cluster mode (`showMultiCluster`), add
your cluster label to the selector as well.

The forward-plugin queries use the metric names from CoreDNS 1.11 onwards. On
older CoreDNS (`corednsLegacyForwardMetrics: true`), use the `coredns_forward_*`
names listed in the [README](README.md#coredns-versions) and drop the
`proxy_name` matcher.

Pod labels, Deployment names and the ConfigMap name vary between
distributions. The commands below assume the common `k8s-app=kube-dns` pod
label and a `coredns` ConfigMap in `kube-system`. To see the running
configuration:

```sh
kubectl -n kube-system get pods -l k8s-app=kube-dns -o wide
kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}'
```

The CoreDNS image has no shell. To run `dig` from inside a CoreDNS pod's
network namespace, attach an ephemeral debug container:

```sh
kubectl -n kube-system debug -it <coredns-pod> --image=nicolaka/netshoot --target=coredns -- bash
```

## Alert Name: CoreDNSDown

**Severity:** critical. **Fires when** Prometheus has had no CoreDNS target
with `up == 1` for 15 minutes. In multi-cluster mode it fires per cluster, for
a cluster that had a CoreDNS target in the last hour but has none up now.

### Impact

If CoreDNS has stopped, name resolution in the cluster fails. Most workloads
will fail soon after. If only scraping is broken, DNS works, but these alerts
and the dashboard are blind.

### Diagnosis

1. Check whether CoreDNS is running:
   `kubectl -n kube-system get pods -l k8s-app=kube-dns`. For pods that aren't
   `Running`, check `kubectl -n kube-system describe pod <pod>` and
   `kubectl -n kube-system logs <pod> --previous`. A recent Corefile change
   with a syntax error, or the `loop` plugin detecting a forwarding loop, makes
   CoreDNS exit at start-up.
2. Check whether resolution works:
   `kubectl run -it --rm dnstest --image=busybox:1.36 --restart=Never -- nslookup kubernetes.default`.
3. If CoreDNS is healthy, check scraping:
   - Does `up{job="kube-dns"}` return anything? If it returns nothing, the
     selector doesn't match your scrape job. Many setups, such as
     kube-prometheus-stack, name the job `coredns`. Set `corednsSelector` to
     match.
   - If `up` is 0, look at the target's error on Prometheus's Targets page. Common
     causes are a NetworkPolicy blocking port 9153, or a Corefile without the
     `prometheus :9153` line.

### Mitigation

- Roll back a bad Corefile change, or fix whatever stops the pods starting.
- Fix the scrape configuration or `corednsSelector` if only monitoring is
  broken.

## Alert Name: CoreDNSLatencyHigh

**Severity:** critical. **Fires when** the 99th percentile of CoreDNS's
response time, for a `server` and `zone`, has been above
`corednsLatencyCriticalSeconds` (default 4s) for 10 minutes.

### Impact

Clients wait for answers or time out. The glibc resolver's default timeout is
5s, so a p99 above 4s means some lookups are close to failing. Applications see
slow start-up and request timeouts.

### Diagnosis

The duration covers the whole time CoreDNS spends on a query, including
waiting for upstream servers. The *forward* plugin gives up on a query after
5s if no upstream has answered, and returns `SERVFAIL`. A p99 near 4–5s
usually means forwarded queries are timing out, rather than CoreDNS being slow
itself.

1. Check for forward problems first: `CoreDNSErrorsHigh`, and the
   `CoreDNSForward*` alerts. Look at the upstream latency per upstream:
   ```promql
   histogram_quantile(0.99, sum by (to, le) (rate(coredns_proxy_request_duration_seconds_bucket{job="kube-dns",proxy_name="forward"}[5m])))
   ```
2. Check for CPU throttling:
   ```promql
   sum by (pod) (rate(container_cpu_cfs_throttled_periods_total{namespace="kube-system",container="coredns"}[5m]))
     /
   sum by (pod) (rate(container_cpu_cfs_periods_total{namespace="kube-system",container="coredns"}[5m]))
   ```
   If this returns nothing, the container has no CPU limit, so it can't be
   throttled.
3. Check for a jump in query rate:
   `sum(rate(coredns_dns_requests_total{job="kube-dns"}[5m]))`.

### Mitigation

- If upstreams are the cause, see the `CoreDNSForward*` sections below.
- If CoreDNS is short of CPU, raise its CPU limit or add replicas.
- A high query rate is often made worse by the Kubernetes default of
  `ndots:5`. Each external name is first tried with every search domain, and
  each attempt gets an NXDOMAIN. Lower `ndots` for the noisiest workloads, use
  fully qualified names with a trailing dot, or deploy NodeLocal DNSCache.

## Alert Name: CoreDNSErrorsHigh

**Severity:** warning above 1%, critical above 3%. **Fires when** that share of
all CoreDNS responses has been `SERVFAIL` for 10 minutes.

### Impact

Clients get `SERVFAIL` and their lookups fail. Most resolvers don't cache
`SERVFAIL` for long, so the failures stay visible to applications.

### Diagnosis

1. See where the `SERVFAIL`s come from:
   ```promql
   sum by (server, zone, plugin) (rate(coredns_dns_responses_total{job="kube-dns",rcode="SERVFAIL"}[5m]))
   ```
   Series with no `plugin` label are failures where CoreDNS wrote the
   `SERVFAIL` itself, because a plugin returned an error without writing a
   reply. For the *forward* plugin, that means no upstream answered within the
   5s deadline, or every upstream was marked unhealthy and
   `failfast_all_unhealthy_upstreams` is set. These timeouts are *not* counted
   by `CoreDNSForwardErrorsHigh`, which only sees replies that arrived.
2. Read the CoreDNS logs. The *errors* plugin logs each failure, for example
   `[ERROR] plugin/errors: 2 example.com. A: read udp ...: i/o timeout`. The log
   shows which names and which upstreams are involved.
3. If an upstream returned the `SERVFAIL`, `CoreDNSForwardErrorsHigh` usually
   fires for it too.

### Mitigation

Follow the forward sections below if upstreams are the cause. If the failures
come from the *kubernetes* plugin, check that CoreDNS can reach the Kubernetes
API server.

## Alert Name: CoreDNSForwardLatencyHigh

**Severity:** critical. **Fires when** the 99th percentile of replies from one
upstream (`to`) has taken longer than `corednsForwardLatencyCriticalSeconds`
(default 4s) for 10 minutes.

### Impact

Queries sent to that upstream are slow. This feeds straight into
`CoreDNSLatencyHigh`.

### Diagnosis

Only replies that arrive are measured. Queries that time out aren't. The
*forward* plugin's default `read_timeout` is 2s, so with plain DNS upstreams no
measured reply can take much more than 2s. With the default threshold, this
alert can then only fire if `read_timeout` has been raised, or for DNS-over-TLS
upstreams, where the time to set up the connection is included. Slow
plain-DNS upstreams more often show up as timeouts in `CoreDNSErrorsHigh`.
Consider lowering `corednsForwardLatencyCriticalSeconds` below your
`read_timeout`.

1. Find the slow upstream:
   ```promql
   histogram_quantile(0.99, sum by (to, le) (rate(coredns_proxy_request_duration_seconds_bucket{job="kube-dns",proxy_name="forward"}[5m])))
   ```
2. Time a query from a CoreDNS pod's network namespace, as shown at the top of
   this runbook: `dig @<upstream-ip> -p <port> example.com`.

### Mitigation

Remove or replace the slow upstream in the Corefile's `forward` line, or fix
the network path to it. With several upstreams, the default `random` policy
spreads queries across all of them. `policy sequential` prefers the first in
the list.

## Alert Name: CoreDNSForwardErrorsHigh

**Severity:** warning above 1%, critical above 3%. **Fires when** that share
of the replies from one upstream (`to`) has been `SERVFAIL` for 10 minutes.

### Impact

CoreDNS passes the upstream's `SERVFAIL` on to clients, so those lookups fail.

### Diagnosis

This counts only replies the upstream sent. Timeouts and connection errors
aren't counted here. They appear in `CoreDNSErrorsHigh` and the health-check
alerts.

1. Check whether one upstream or all of them are affected:
   ```promql
   sum by (to) (rate(coredns_proxy_request_duration_seconds_count{job="kube-dns",proxy_name="forward",rcode="SERVFAIL"}[5m]))
     /
   sum by (to) (rate(coredns_proxy_request_duration_seconds_count{job="kube-dns",proxy_name="forward"}[5m]))
   ```
2. Use the CoreDNS logs to find which names fail, then query the upstream
   directly: `dig @<upstream-ip> <name>`. If only some domains fail, the cause
   is usually outside the cluster. For example, the domain's authoritative
   servers may be unreachable, or its DNSSEC may be broken, so a validating
   upstream refuses to answer for it.

### Mitigation

- If one upstream fails names that the others resolve, remove it, or add
  `failover SERVFAIL` to the `forward` block so CoreDNS retries on the next
  upstream.
- If every upstream fails the same names, the problem lies with those domains
  and can't be fixed in CoreDNS.

## Alert Name: CoreDNSForwardHealthcheckFailureCount

**Severity:** warning. **Fires when** health checks to one upstream (`to`) have
kept failing for 10 minutes.

### Impact

Once a check has failed `max_fails` times in a row (default 2), CoreDNS marks
the upstream down and stops sending it queries. Resolution keeps working
through the remaining upstreams, but with less redundancy. If all of them go
down, `CoreDNSForwardHealthcheckBrokenCount` fires.

### Diagnosis

CoreDNS starts health-checking an upstream after a query to it fails. It then
sends a `. IN NS` query every 0.5s (the `health_check` interval) until one gets
a reply. Only timeouts and network errors count as failures. Any reply,
including `SERVFAIL` or `REFUSED`, counts as healthy. So this alert means the
upstream has been unreachable from CoreDNS, not that it answers badly. A rate
of about 2 per second per CoreDNS pod means every check is failing.

1. Find the upstream:
   ```promql
   sum by (to) (rate(coredns_proxy_healthcheck_failures_total{job="kube-dns",proxy_name="forward"}[5m]))
   ```
2. From a CoreDNS pod's network namespace, as shown at the top of this
   runbook: `dig @<upstream-ip> -p <port> . NS +time=2 +tries=1`. Try it from
   pods on different nodes.
3. Check the usual suspects. Is there an egress NetworkPolicy or firewall
   rule? Is the upstream reachable over the address family in use, IPv4 or
   IPv6? Does the upstream silently drop queries from the cluster's source
   addresses?

### Mitigation

Restore the network path, or remove the upstream from the Corefile's `forward`
line. If the Corefile has the *reload* plugin, CoreDNS picks up ConfigMap
changes on its own. Allow a minute or two for the ConfigMap to reach the pods.

## Alert Name: CoreDNSForwardHealthcheckBrokenCount

**Severity:** warning. **Fires when** CoreDNS has kept finding every upstream
of a `forward` block marked down, for 10 minutes.

### Impact

With every upstream marked down, CoreDNS sends each query to a randomly chosen
upstream anyway. If `failfast_all_unhealthy_upstreams` is set, it answers
`SERVFAIL` straight away instead. Expect slow lookups and `SERVFAIL`s, and
`CoreDNSErrorsHigh`.

### Diagnosis

All upstreams failing at once usually means CoreDNS's own outbound network is
broken, rather than every upstream at the same moment. This metric has no `to`
label, so use the `CoreDNSForwardHealthcheckFailureCount` alerts to see which
upstreams are affected. Then check egress from the CoreDNS pods, as described
there. Check whether only some pods are affected, for example those on one
node:

```promql
sum by (pod) (rate(coredns_forward_healthcheck_broken_total{job="kube-dns"}[5m]))
```

### Mitigation

Restore outbound DNS from the CoreDNS pods, which may be blocked by a
NetworkPolicy, a node firewall or broken node networking. Alternatively, point
the `forward` block at upstreams that the pods can reach.
