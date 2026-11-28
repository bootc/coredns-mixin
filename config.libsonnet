{
  _config+:: {
    corednsSelector: 'job="kube-dns"',
    instanceLabel: 'pod',

    grafanaDashboardIDs+: {
      'coredns.json': 'thael1rie7ohG6OY3eMeisahtee2iGoo1gooGhuu',
    },

    pluginNameLabel: 'name',
    kubernetesPlugin: false,

    // CoreDNS 1.11 moved the forward plugin's request and health-check metrics
    // to shared coredns_proxy_* names, told apart by a proxy_name label. Set
    // corednsLegacyForwardMetrics to true to query the pre-1.11
    // coredns_forward_* names instead.
    corednsLegacyForwardMetrics: false,
    corednsForwardProxyName: 'forward',

    // Derived from the two settings above.
    corednsForwardSelector:
      if self.corednsLegacyForwardMetrics
      then self.corednsSelector
      else '%s,proxy_name="%s"' % [self.corednsSelector, self.corednsForwardProxyName],
    corednsForwardRequestDurationMetric:
      if self.corednsLegacyForwardMetrics
      then 'coredns_forward_request_duration_seconds'
      else 'coredns_proxy_request_duration_seconds',
    // Before 1.11 these were separate counters, incremented at the same point
    // as the duration histogram. From 1.11 the histogram's _count replaces both.
    corednsForwardRequestsMetric:
      if self.corednsLegacyForwardMetrics
      then 'coredns_forward_requests_total'
      else 'coredns_proxy_request_duration_seconds_count',
    corednsForwardResponsesMetric:
      if self.corednsLegacyForwardMetrics
      then 'coredns_forward_responses_total'
      else 'coredns_proxy_request_duration_seconds_count',
    corednsForwardHealthcheckFailuresMetric:
      if self.corednsLegacyForwardMetrics
      then 'coredns_forward_healthcheck_failures_total'
      else 'coredns_proxy_healthcheck_failures_total',

    // Range for rate() in dashboard queries. Grafana 7.2+ provides
    // $__rate_interval; set grafana72 to false on older Grafana to use a
    // fixed 5m window instead.
    grafana72: true,
    grafanaIntervalVar: if self.grafana72 then '$__rate_interval' else '5m',

    // For a Prometheus that holds several clusters' metrics, told apart by
    // clusterLabel. Adds a cluster selector to the dashboard and makes
    // CoreDNSDown fire per cluster. The other alerts keep clusterLabel
    // already, since they aggregate with without().
    showMultiCluster: false,
    clusterLabel: 'cluster',

    grafana+: {
      dashboardNamePrefix: '',
      dashboardTags: ['coredns-mixin'],

      // The default refresh time for all dashboards, default to 10s
      refresh: '10s',
    },
  },
}
