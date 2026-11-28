// Alerts rendered with showMultiCluster; used by tests-multicluster.yaml.
std.manifestYamlDoc(((import '../mixin.libsonnet') + {
                       _config+:: { showMultiCluster: true },
                     }).prometheusAlerts)
