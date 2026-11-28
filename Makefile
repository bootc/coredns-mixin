JSONNET_ARGS := -n 2 --max-blank-lines 2 --string-style s --comment-style s
ifneq (,$(shell which jsonnetfmt))
	JSONNET_FMT_CMD := jsonnetfmt
else
	JSONNET_FMT_CMD := jsonnet
	JSONNET_FMT_ARGS := fmt $(JSONNET_ARGS)
endif
JSONNET_FMT := $(JSONNET_FMT_CMD) $(JSONNET_FMT_ARGS)

all: fmt prometheus_alerts.yaml prometheus_alerts_legacy.yaml prometheus_alerts_multicluster.yaml dashboards_out lint test 

fmt:
	find . -name 'vendor' -prune -o -name '*.libsonnet' -print -o -name '*.jsonnet' -print | \
		xargs -n 1 -- $(JSONNET_FMT) -i

prometheus_alerts.yaml: mixin.libsonnet config.libsonnet lib/alerts.jsonnet alerts/*.libsonnet
	jsonnet -J vendor -S lib/alerts.jsonnet > $@

prometheus_alerts_legacy.yaml: mixin.libsonnet config.libsonnet lib/alerts-legacy.jsonnet alerts/*.libsonnet
	jsonnet -J vendor -S lib/alerts-legacy.jsonnet > $@

prometheus_alerts_multicluster.yaml: mixin.libsonnet config.libsonnet lib/alerts-multicluster.jsonnet alerts/*.libsonnet
	jsonnet -J vendor -S lib/alerts-multicluster.jsonnet > $@

dashboards_out: mixin.libsonnet config.libsonnet lib/dashboards.jsonnet dashboards/*.libsonnet
	@mkdir -p dashboards_out
	jsonnet -J vendor -m dashboards_out lib/dashboards.jsonnet

lint: prometheus_alerts.yaml prometheus_alerts_legacy.yaml prometheus_alerts_multicluster.yaml
	find . -name 'vendor' -prune -o -name '*.libsonnet' -print -o -name '*.jsonnet' -print | \
		while read f; do \
			$(JSONNET_FMT) "$$f" | diff -u "$$f" - || exit 1; \
		done

	promtool check rules prometheus_alerts.yaml prometheus_alerts_legacy.yaml prometheus_alerts_multicluster.yaml

clean:
	rm -rf dashboards_out prometheus_alerts.yaml prometheus_alerts_legacy.yaml prometheus_alerts_multicluster.yaml

test: prometheus_alerts.yaml prometheus_alerts_legacy.yaml prometheus_alerts_multicluster.yaml
	promtool test rules tests.yaml tests-legacy.yaml tests-multicluster.yaml
