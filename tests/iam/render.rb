# Run with Ruby, Minitest and Helm from any directory.
require "digest"
require "json"
require "minitest/autorun"
require "open3"
require "yaml"

class IamChartTest < Minitest::Test
  CHART = File.expand_path("../../charts/iam", __dir__)
  IAM_KINDS = %w[OIDCProvider IdentityPool Role RoleBinding].freeze

  def setup
    @values = YAML.safe_load_file(File.join(__dir__, "values.yaml"))
    @args = []
  end

  def render(error: nil, values: @values, args: @args)
    @docs = []
    output, err, status = Open3.capture3("helm", "template", "iam", CHART, "-n", "sn-system", *args,
                                         "-f", "-", stdin_data: values.to_json)
    if error
      refute status.success?, "Expected Helm to reject invalid values"
      assert_includes err, error
      return
    end
    assert status.success?, err
    @docs = YAML.load_stream(output).compact
  end

  def objects(kind)
    @docs.select { |r| r["kind"] == kind }
  end

  def object(kind, name = "iam", namespace: "sn-system")
    found = objects(kind).find { |r| r.dig("metadata", "name") == name && r.dig("metadata", "namespace") == namespace }
    refute_nil found, "Missing #{kind} #{namespace}/#{name}"
    found
  end

  def deployment
    object("Deployment")
  end

  def container
    deployment.dig("spec", "template", "spec", "containers").first
  end

  def toml
    object("ConfigMap", "iam-config").dig("data", "iam.toml")
  end

  def with_values(patch)
    @values = @values.merge(patch)
  end

  def selector
    { "app.kubernetes.io/instance" => "iam", "app.kubernetes.io/name" => "iam-service" }
  end

  def test_default_objects
    render(values: {})
    kinds = @docs.map { |r| r["kind"] }.tally
    assert_equal({ "ServiceAccount" => 1, "ClusterRole" => 1, "ClusterRoleBinding" => 1, "ConfigMap" => 2,
                   "Deployment" => 1, "Service" => 1, "PodDisruptionBudget" => 1, "HorizontalPodAutoscaler" => 1 }, kinds)
    refute deployment["spec"].key?("replicas"), "autoscaling is on by default"
    assert_equal "docker.io/streamnative/iam:v2.0.2", container["image"]
    assert_equal "v2.0.2", deployment.dig("metadata", "labels", "app.kubernetes.io/version")
    @docs.each do |doc|
      labels = doc.dig("metadata", "labels") || {}
      refute labels.keys.any? { |k| k.start_with?("iam.k8s.streamnative.io/") }, "#{doc["kind"]} has owner labels"
    end

    render(values: {}, args: %w[--api-versions autoscaling.k8s.io/v1/VerticalPodAutoscaler])
    object("HorizontalPodAutoscaler")
    object("VerticalPodAutoscaler")
  end

  def test_iam_client
    render
    cm = object("ConfigMap", "iam-client")
    assert_equal({ "target" => "iam.sn-system.svc.cluster.local:9090" }, cm["data"])

    with_values("iamClient" => { "namespace" => "operators", "target" => "proxy.example.org:19090" })
    render
    assert_equal "proxy.example.org:19090", object("ConfigMap", "iam-client", namespace: "operators").dig("data", "target")

    with_values("iamClient" => { "create" => false })
    render
    assert_empty objects("ConfigMap").select { |c| c.dig("metadata", "name") == "iam-client" }

    with_values("iamClient" => { "target" => "no-port" })
    render(error: "iamClient")
  end

  def test_name_override
    with_values("nameOverride" => "iam-service")
    render
    object("Deployment", "iam-service")
    assert_equal "iam-service.sn-system.svc.cluster.local:9090", object("ConfigMap", "iam-client").dig("data", "target")
    assert_equal "sn-system-iam-service", objects("ClusterRole").first.dig("metadata", "name")
  end

  def test_image
    render
    assert_equal "docker.io/streamnative/iam@#{@values.dig("image", "digest")}", container["image"]
    refute container.key?("imagePullPolicy")

    with_values("image" => { "repository" => "registry.example.org/iam", "tag" => "2.0.1", "pullPolicy" => "IfNotPresent" })
    render
    assert_equal "registry.example.org/iam:2.0.1", container["image"]
    assert_equal "IfNotPresent", container["imagePullPolicy"]
    assert_equal "2.0.1", deployment.dig("metadata", "labels", "app.kubernetes.io/version")

    with_values("image" => { "repository" => "docker.io/streamnative/iam", "digest" => "sha256:abc" })
    render(error: "digest")
  end

  def test_deployment
    render
    spec = deployment["spec"]
    pod = spec.dig("template", "spec")
    refute spec.key?("replicas")
    assert_equal({ "type" => "RollingUpdate", "rollingUpdate" => { "maxUnavailable" => 0, "maxSurge" => 1 } }, spec["strategy"])
    assert_equal selector, spec.dig("selector", "matchLabels")
    assert_equal "iam", pod["serviceAccountName"]
    assert_equal 25, pod["terminationGracePeriodSeconds"]
    assert_equal({ "runAsNonRoot" => true, "runAsUser" => 65532, "runAsGroup" => 65532,
                   "seccompProfile" => { "type" => "RuntimeDefault" } }, pod["securityContext"])
    assert_equal [{ "name" => "registry" }], pod["imagePullSecrets"]
    assert_equal %w[--config /etc/iam/config/iam.toml], container["args"]
    assert_equal({ "grpc" => 9090, "http" => 8080, "metrics" => 9464 },
                 container["ports"].to_h { |p| [p["name"], p["containerPort"]] })
    probes = %w[livenessProbe readinessProbe startupProbe].to_h { |p| [p, container[p]] }
    assert_equal({ "path" => "/healthz", "port" => "http" }, probes["livenessProbe"]["httpGet"])
    assert_equal({ "path" => "/readyz", "port" => "http" }, probes["readinessProbe"]["httpGet"])
    assert_equal [5, 2], probes["readinessProbe"].values_at("periodSeconds", "failureThreshold")
    assert_equal [2, 30], probes["startupProbe"].values_at("periodSeconds", "failureThreshold")
    assert_equal "FallbackToLogsOnError", container["terminationMessagePolicy"]
    assert_equal({ "allowPrivilegeEscalation" => false, "readOnlyRootFilesystem" => true,
                   "capabilities" => { "drop" => ["ALL"] } }, container["securityContext"])
    assert_equal [{ "name" => "config", "configMap" => { "name" => "iam-config" } }], pod["volumes"]
    assert_equal %w[topology.kubernetes.io/zone kubernetes.io/hostname], pod["topologySpreadConstraints"].map { |c| c["topologyKey"] }
    labels = spec.dig("template", "metadata", "labels")
    assert_equal "true", labels["metrics.cloud.streamnative.io/scrape"]
    annotations = spec.dig("template", "metadata", "annotations")
    assert_equal "9464", annotations["prometheus.io/port"]
    assert_equal Digest::SHA256.hexdigest(toml), annotations["cloud.streamnative.io/checksum-config"]
  end

  def test_memory_limit_required
    with_values("pod" => { "resources" => { "limits" => { "memory" => nil } } })
    render(error: "pod.resources.limits.memory is required")
  end

  def test_config
    with_values("config" => {
      "limits" => { "request-timeout-seconds" => 30, "max-request-bytes" => 2048 },
      "connections" => { "http2" => { "max-concurrent-streams" => 100 } },
      "datastore" => { "namespaces" => %w[west east west] },
    })
    render(args: %w[--set config.datastore.source=kubernetes])
    assert_equal <<~TOML.chomp, toml.chomp
      [connections]
      [connections.http2]
      max-concurrent-streams = 100

      [datastore]
      namespaces = ['west', 'east', 'west']
      source = 'kubernetes'

      [limits]
      max-request-bytes = 2048
      request-timeout-seconds = 30

      [server]
      grpc = '0.0.0.0:9090'
      http = '0.0.0.0:8080'
      metrics = '0.0.0.0:9464'
    TOML

    # A provider in the config, with a KubernetesSecret token list: arrays of tables, then the list's table.
    with_values("config" => { "authentication" => { "providers" => [{
      "name" => "keys", "discovery-url" => "https://issuer.example.com/.well-known/openid-configuration",
      "revocation" => { "type" => "KubernetesSecret", "name" => "oidc-token-lists", "key" => "revocation-list.json",
                        "namespace" => "'pulsar'" },
      "pools" => [{ "name" => "keys", "expression" => "'pulsar' in claims.aud" }],
    }] } })
    render
    assert_includes toml, <<~TOML
      [authentication]
      [[authentication.providers]]
      discovery-url = 'https://issuer.example.com/.well-known/openid-configuration'
      name = 'keys'

      [[authentication.providers.pools]]
      expression = "'pulsar' in claims.aud"
      name = 'keys'

      [authentication.providers.revocation]
      key = 'revocation-list.json'
      name = 'oidc-token-lists'
      namespace = "'pulsar'"
      type = 'KubernetesSecret'
    TOML

    with_values("config" => { "server" => { "grpc" => "0.0.0.0:1" } })
    render(error: "the server table belongs to the chart")
    with_values("config" => { "datastore" => { "namespaces" => ["Not_A_Namespace"] } })
    render(error: "is not a namespace name")
    with_values("config" => { "limits" => { "request-timeout-seconds" => nil } })
    render(error: "TOML has no null")
  end

  def rules(doc)
    doc["rules"].map { |r| [r["apiGroups"], r["resources"], r["resourceNames"]] }
  end

  def test_cluster_wide_rbac
    render
    role = objects("ClusterRole").first
    assert_equal "sn-system-iam", role.dig("metadata", "name")
    assert_equal [[["k8s.streamnative.io"], %w[roles rolebindings oidcproviders identitypools clusterroles], nil],
                  [[""], ["secrets"], ["oidc-token-lists"]]], rules(role)
    # Token lists are read with get; nothing in the config watches them, so no list or watch on Secrets.
    assert_equal [%w[get list watch], %w[get]], role["rules"].map { |r| r["verbs"] }
    binding = objects("ClusterRoleBinding").first
    assert_equal [{ "kind" => "ServiceAccount", "name" => "iam", "namespace" => "sn-system" }], binding["subjects"]
    assert_empty objects("Role")

    with_values("revocationSecrets" => [])
    render
    refute rules(objects("ClusterRole").first).any? { |r| r[1] == ["secrets"] }
  end

  def provider_with_lists(revocation, permanent)
    { "authentication" => { "providers" => [{
      "name" => "keys", "discovery-url" => "https://issuer.example.com/.well-known/openid-configuration",
      "revocation" => { "type" => "KubernetesSecret", "name" => revocation, "key" => "revocation-list.json",
                        "namespace" => "'pulsar'" },
      "permanent-tokens" => { "type" => "KubernetesSecret", "name" => permanent, "key" => "permanent.json",
                              "namespace" => "'pulsar'" },
      "pools" => [{ "name" => "keys", "expression" => "'pulsar' in claims.aud" }],
    }] } }
  end

  def test_secret_watch_only_for_config_providers
    # The config's providers' Secrets are watched in every namespace: list and watch by name, only those granted.
    with_values("config" => provider_with_lists("oidc-token-lists", "not-granted"))
    render
    secrets = objects("ClusterRole").first["rules"].select { |r| r["resources"] == ["secrets"] }
    assert_equal [[["oidc-token-lists"], %w[get]], [["oidc-token-lists"], %w[list watch]]],
                 secrets.map { |r| [r["resourceNames"], r["verbs"]] }

    # With namespaces, a Role can't grant a watch in every namespace: get only, in each Role.
    with_values("config" => provider_with_lists("oidc-token-lists", "oidc-token-lists")
                  .merge("datastore" => { "namespaces" => %w[west] }))
    render
    assert_equal [[["k8s.streamnative.io"], ["clusterroles"], nil]], rules(objects("ClusterRole").first)
    role = object("Role", "sn-system-iam", namespace: "west")
    assert_equal [%w[get list watch], %w[get]], role["rules"].map { |r| r["verbs"] }
  end

  def test_namespaced_rbac
    with_values("config" => { "datastore" => { "namespaces" => %w[west east] } })
    render
    assert_equal [[["k8s.streamnative.io"], ["clusterroles"], nil]], rules(objects("ClusterRole").first)
    %w[east west].each do |ns|
      role = object("Role", "sn-system-iam", namespace: ns)
      assert_equal [[["k8s.streamnative.io"], %w[roles rolebindings oidcproviders identitypools], nil],
                    [[""], ["secrets"], ["oidc-token-lists"]]], rules(role)
      binding = object("RoleBinding", "sn-system-iam", namespace: ns)
      assert_equal "Role", binding.dig("roleRef", "kind")
    end

    # [] means every namespace; anything else that isn't a list is refused, never read as empty (cluster-wide).
    with_values("config" => { "datastore" => { "namespaces" => [] } })
    render
    assert_empty objects("Role")
    [false, 0, "", {}].each do |bad|
      with_values("config" => { "datastore" => { "namespaces" => bad } })
      render(error: "namespaces")
    end
    [false, 0, "", []].each do |bad|
      with_values("config" => { "datastore" => bad })
      render(error: "datastore")
    end
    render(args: %w[--set config.datastore.namespaces=false], values: @values.merge("config" => {}), error: "namespaces")
  end

  def test_api_groups
    with_values("rbac" => { "apiGroups" => ["example.org"] })
    render
    assert_equal [["example.org"]], objects("ClusterRole").first["rules"].map { |r| r["apiGroups"] }.uniq.reject { |g| g == [""] }
    with_values("rbac" => { "apiGroups" => [] })
    render(error: "apiGroups")
  end

  def test_service
    render(args: %w[--kube-version 1.31.0])
    service = object("Service")
    assert_equal "PreferClose", service.dig("spec", "trafficDistribution")
    assert_equal [["grpc", 9090, "grpc"], ["http", 8080, "http"], ["http-metrics", 9464, "http"]],
                 service.dig("spec", "ports").map { |p| p.values_at("name", "port", "appProtocol") }
    render(args: %w[--kube-version 1.30.0])
    refute object("Service")["spec"].key?("trafficDistribution")
  end

  def test_autoscaling
    with_values("autoscaling" => { "enabled" => false })
    render
    assert_equal 2, deployment.dig("spec", "replicas")
    assert_empty objects("HorizontalPodAutoscaler")

    with_values("autoscaling" => { "enabled" => true, "minReplicas" => 3, "maxReplicas" => 6 })
    render
    refute deployment["spec"].key?("replicas")
    hpa = object("HorizontalPodAutoscaler")
    assert_equal [3, 6], hpa["spec"].values_at("minReplicas", "maxReplicas")
    assert_equal 70, hpa.dig("spec", "metrics", 0, "resource", "target", "averageUtilization")
    assert_equal({ "maxUnavailable" => 1, "selector" => { "matchLabels" => selector } }, object("PodDisruptionBudget")["spec"])

    with_values("autoscaling" => { "enabled" => true, "minReplicas" => 7, "maxReplicas" => 6 })
    render(error: "is over maxReplicas")
    with_values("autoscaling" => { "enabled" => true }, "pod" => { "resources" => { "requests" => { "cpu" => nil } } })
    render(error: "requests.cpu is required")
  end

  # The pods never all restart at once: rollouts surge before they stop a pod, evictions go one at a time, and there
  # are always at least two pods.
  def test_availability
    defaults = YAML.safe_load_file(File.join(CHART, "values.yaml"))
    assert_operator defaults["replicas"], :>=, 2
    assert_operator defaults.dig("autoscaling", "minReplicas"), :>=, 2

    render(values: {}, args: %w[--api-versions autoscaling.k8s.io/v1/VerticalPodAutoscaler])
    spec = deployment["spec"]
    assert_equal({ "type" => "RollingUpdate", "rollingUpdate" => { "maxUnavailable" => 0, "maxSurge" => 1 } }, spec["strategy"])
    assert_equal 10, spec["minReadySeconds"]
    pdb = object("PodDisruptionBudget")
    assert_equal 1, pdb.dig("spec", "maxUnavailable")
    assert_equal spec.dig("selector", "matchLabels"), pdb.dig("spec", "selector", "matchLabels")
    assert_equal spec.dig("selector", "matchLabels"),
                 spec.dig("template", "metadata", "labels").slice(*spec.dig("selector", "matchLabels").keys)
    assert_operator object("HorizontalPodAutoscaler").dig("spec", "minReplicas"), :>=, 2
    assert_operator object("VerticalPodAutoscaler").dig("spec", "updatePolicy", "minReplicas"), :>=, 2
    readiness = container["readinessProbe"]
    assert_equal "/readyz", readiness.dig("httpGet", "path")

    with_values("minReadySeconds" => 30)
    render
    assert_equal 30, deployment.dig("spec", "minReadySeconds")

    with_values("autoscaling" => { "enabled" => true, "minReplicas" => 1 })
    render(error: "autoscaling.minReplicas is 1")
    with_values("autoscaling" => { "enabled" => false }, "replicas" => 1)
    render(error: "replicas is 1")
    with_values("autoscaling" => { "enabled" => false }, "replicas" => 1, "podDisruptionBudget" => { "enabled" => false })
    render
    assert_equal 1, deployment.dig("spec", "replicas")
    assert_empty objects("PodDisruptionBudget")
  end

  def test_vertical_autoscaling
    render
    assert_empty objects("VerticalPodAutoscaler")
    render(args: %w[--api-versions autoscaling.k8s.io/v1/VerticalPodAutoscaler])
    vpa = object("VerticalPodAutoscaler")
    assert_equal "Recreate", vpa.dig("spec", "updatePolicy", "updateMode")
    assert_equal ["memory"], vpa.dig("spec", "resourcePolicy", "containerPolicies", 0, "controlledResources")

    with_values("verticalAutoscaling" => { "enabled" => false })
    render(args: %w[--api-versions autoscaling.k8s.io/v1/VerticalPodAutoscaler])
    assert_empty objects("VerticalPodAutoscaler")
  end

  def test_istio
    render
    assert_empty objects("PeerAuthentication")

    with_values("istio" => { "enabled" => true })
    render
    assert_equal "default", deployment.dig("spec", "template", "metadata", "labels", "istio.io/rev")
    assert_equal "PERMISSIVE", object("PeerAuthentication").dig("spec", "mtls", "mode")
    assert_equal "security.istio.io/v1", object("PeerAuthentication")["apiVersion"]
    rule = object("DestinationRule")
    assert_equal "iam.sn-system.svc.cluster.local", rule.dig("spec", "host")
    assert_equal 100, rule.dig("spec", "trafficPolicy", "outlierDetection", "maxEjectionPercent")

    with_values("istio" => { "enabled" => true, "mtls" => { "mode" => "strict" }, "dataplaneMode" => "ambient" })
    render
    labels = deployment.dig("spec", "template", "metadata", "labels")
    assert_equal "ambient", labels["istio.io/dataplane-mode"]
    refute labels.key?("istio.io/rev")
    assert_equal "STRICT", object("PeerAuthentication").dig("spec", "mtls", "mode")

    # An empty mtls object is STRICT, not PERMISSIVE: Helm treats an empty map as false.
    with_values("istio" => { "enabled" => true, "mtls" => {} })
    render
    assert_equal "STRICT", object("PeerAuthentication").dig("spec", "mtls", "mode")
    with_values("istio" => { "enabled" => true, "mtls" => nil })
    render
    assert_equal "PERMISSIVE", object("PeerAuthentication").dig("spec", "mtls", "mode")

    # mode none keeps the pods off the mesh in both modes, whatever the namespace enrolls.
    %w[sidecar ambient].each do |mode|
      with_values("istio" => { "enabled" => true, "dataplaneMode" => mode, "mtls" => { "mode" => "none" } })
      render
      assert_empty objects("PeerAuthentication") + objects("DestinationRule")
      labels = deployment.dig("spec", "template", "metadata", "labels")
      refute labels.key?("istio.io/rev"), mode
      assert_equal "false", labels["sidecar.istio.io/inject"], mode
      assert_equal "none", labels["istio.io/dataplane-mode"], mode
    end
  end

  def test_unknown_values_are_refused
    with_values("replica" => 3)
    render(error: "replica")
  end
end
