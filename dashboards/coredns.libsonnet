local g = import 'github.com/grafana/grafonnet/gen/grafonnet-v10.4.0/main.libsonnet';
local dashboard = g.dashboard;
local variable = dashboard.variable;
local prometheus = g.query.prometheus;
local stat = g.panel.stat;
local timeSeries = g.panel.timeSeries;

{
  _config+:: {
    corednsSelector: 'job="kube-dns"',
  },

  grafanaDashboards+:: {
    'coredns.json':
      // In multi-cluster mode every query also filters on $cluster.
      // corednsForwardSelector is built from corednsSelector, so it gets the
      // filter too.
      local cfg = $._config + (
        if $._config.showMultiCluster
        then { corednsSelector: '%s=~"$cluster",%s' % [$._config.clusterLabel, super.corednsSelector] }
        else {}
      );

      local datasourceVariable =
        variable.datasource.new('datasource', 'prometheus')
        + variable.datasource.generalOptions.withLabel('Data Source');

      local labelVariable(name, label, selector, allValue=null) =
        variable.query.new(name)
        + variable.query.withDatasourceFromVariable(datasourceVariable)
        + variable.query.queryTypes.withLabelValues(label, 'coredns_build_info{%s}' % selector)
        + variable.query.refresh.onTime()
        + variable.query.selectionOptions.withIncludeAll(true, allValue)
        + variable.query.withSort(1);

      // The cluster list is unfiltered; the instance list follows $cluster.
      local clusterVariable = labelVariable('cluster', $._config.clusterLabel, $._config.corednsSelector, allValue='.*');
      local instanceVariable = labelVariable('instance', cfg.instanceLabel, cfg.corednsSelector);

      local target(expr, legendFormat='') =
        prometheus.new('${%s}' % datasourceVariable.name, expr % cfg)
        + prometheus.withLegendFormat(legendFormat % cfg);

      // The old dashboard laid panels out in rows 12 spans wide; Grafana's
      // grid is 24 columns.
      local width(span) = { gridPos+: { w: span * 2 } };

      local statPanel(title, span, calc, unit='none', targets) =
        stat.new(title)
        + stat.queryOptions.withDatasource('prometheus', '${%s}' % datasourceVariable.name)
        + stat.queryOptions.withTargets(targets)
        + stat.options.reduceOptions.withCalcs([calc])
        + stat.options.withColorMode('none')
        + stat.options.withGraphMode('none')
        + stat.standardOptions.withUnit(unit)
        + width(span);

      local graphPanel(title, span, unit, targets) =
        timeSeries.new(title)
        + timeSeries.queryOptions.withDatasource('prometheus', '${%s}' % datasourceVariable.name)
        + timeSeries.queryOptions.withTargets(targets)
        + timeSeries.standardOptions.withUnit(unit)
        + timeSeries.standardOptions.withMin(0)
        + timeSeries.fieldConfig.defaults.custom.withFillOpacity(10)
        + timeSeries.options.tooltip.withMode('multi')
        + width(span);

      local upCount =
        statPanel('Up', 1, 'min', targets=[
          target('sum(up{%(corednsSelector)s})'),
        ]);

      local panicsCount =
        statPanel('Panics', 1, 'max', targets=[
          target('sum(coredns_panics_total{%(corednsSelector)s})'),
        ]);

      local rpcRate =
        graphPanel('RPC Rate', 5, 'ops', [
          target('sum(rate(coredns_dns_responses_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (rcode)', '{{rcode}}'),
          target('sum(rate(%(corednsForwardResponsesMetric)s{%(corednsForwardSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (rcode)', 'forward {{rcode}}'),
        ]);

      local requestDuration =
        graphPanel('Request duration 99th quantile', 5, 's', [
          target('histogram_quantile(0.99, sum(rate(coredns_dns_request_duration_seconds_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (server, zone, le))', '{{server}} {{zone}}'),
          target('histogram_quantile(0.99, sum(rate(%(corednsForwardRequestDurationMetric)s_bucket{%(corednsForwardSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (to, le))', 'forward {{to}}'),
        ])
        + timeSeries.options.legend.withDisplayMode('table')
        + timeSeries.options.legend.withPlacement('right')
        + timeSeries.options.legend.withCalcs(['lastNotNull']);

      local typeRate =
        graphPanel('Requests (by qtype)', 4, 'ops', [
          target('sum(rate(coredns_dns_requests_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (type)', '{{type}}'),
        ]);

      local zoneRate =
        graphPanel('Requests (by zone)', 4, 'ops', [
          target('sum(rate(coredns_dns_requests_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (zone)', '{{zone}}'),
        ]);

      local forwardRate =
        graphPanel('Forward Requests (by to)', 4, 'ops', [
          target('sum(rate(%(corednsForwardRequestsMetric)s{%(corednsForwardSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (to)', '{{to}}'),
        ]);

      local kubernetesDuration = if $._config.kubernetesPlugin then
        graphPanel('Kubernetes DNS programming duration', 4, 's', [
          target('histogram_quantile(0.99, sum(rate(coredns_kubernetes_dns_programming_duration_seconds_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (service_kind, le))', '99th {{service_kind}}'),
          target('histogram_quantile(0.50, sum(rate(coredns_kubernetes_dns_programming_duration_seconds_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (service_kind, le))', '50th {{service_kind}}'),
        ])
      else
        statPanel('Plugins Enabled', 2, 'min', targets=[
          target('count(sum(coredns_plugin_enabled{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}) by (%(pluginNameLabel)s))'),
        ]);

      local sizeSpan = if $._config.kubernetesPlugin then 4 else 5;

      local requestSize =
        graphPanel('Request size', sizeSpan, 'bytes', [
          target('histogram_quantile(0.99, sum(rate(coredns_dns_request_size_bytes_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (server, zone, proto, le))', '99th {{server}} {{zone}} {{proto}}'),
          target('histogram_quantile(0.50, sum(rate(coredns_dns_request_size_bytes_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (server, zone, proto, le))', '50th {{server}} {{zone}} {{proto}}'),
        ]);

      local responseSize =
        graphPanel('Response size', sizeSpan, 'bytes', [
          target('histogram_quantile(0.99, sum(rate(coredns_dns_response_size_bytes_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (server, zone, proto, le))', '99th {{server}} {{zone}} {{proto}}'),
          target('histogram_quantile(0.50, sum(rate(coredns_dns_response_size_bytes_bucket{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (server, zone, proto, le))', '50th {{server}} {{zone}} {{proto}}'),
        ]);

      local cachePercentage =
        statPanel('Cached', 2, 'min', 'percentunit', [
          target('sum(coredns_cache_hits_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}) / (sum(coredns_cache_misses_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}) + sum(coredns_cache_hits_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}))'),
        ]);

      local cacheRate =
        graphPanel('Cache hit Rate', 5, 'ops', [
          target('sum(rate(coredns_cache_hits_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])) by (type)', '{{type}}'),
          target('sum(rate(coredns_cache_misses_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s]))', 'misses'),
        ]);

      local cacheSize =
        graphPanel('Cache Size', 5, 'short', [
          target('sum(coredns_cache_entries{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}) by (type)', '{{type}}'),
        ]);

      local memory =
        graphPanel('Memory', 4, 'bytes', [
          target('process_resident_memory_bytes{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}', '{{%(instanceLabel)s}}'),
        ]);

      local cpu =
        graphPanel('CPU usage', 4, 'short', [
          target('rate(process_cpu_seconds_total{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}[%(grafanaIntervalVar)s])', '{{%(instanceLabel)s}}'),
        ]);

      local goroutines =
        graphPanel('Goroutines', 4, 'short', [
          target('go_goroutines{%(corednsSelector)s,%(instanceLabel)s=~"$instance"}', '{{%(instanceLabel)s}}'),
        ]);

      dashboard.new('%(dashboardNamePrefix)sCoreDNS' % cfg.grafana)
      + dashboard.withUid($._config.grafanaDashboardIDs['coredns.json'])
      + dashboard.withTags($._config.grafana.dashboardTags)
      + dashboard.withTimezone('browser')
      + dashboard.withEditable(false)
      + dashboard.time.withFrom('now-1h')
      + dashboard.withRefresh($._config.grafana.refresh)
      + dashboard.withVariables(
        [datasourceVariable]
        + (if $._config.showMultiCluster then [clusterVariable] else [])
        + [instanceVariable]
      )
      + dashboard.withPanels(
        g.util.grid.wrapPanels([
          upCount,
          panicsCount,
          rpcRate,
          requestDuration,

          typeRate,
          zoneRate,
          forwardRate,

          cachePercentage,
          cacheRate,
          cacheSize,

          kubernetesDuration,
          requestSize,
          responseSize,

          memory,
          cpu,
          goroutines,
        ], panelHeight=7)
      ),
  },
}
