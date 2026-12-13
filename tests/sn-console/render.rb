# Run with Ruby, Minitest and Helm from any directory.
require "fileutils"
require "tmpdir"
require "json"
require "minitest/autorun"
require "open3"
require "yaml"

class ConsoleChartTest < Minitest::Test
  CHART = File.expand_path("../../charts/sn-console", __dir__)
  def setup
    @values = YAML.safe_load_file(File.join(__dir__, "values.yaml"))
    @proxy = @values.fetch("workloadProxy")
    @api = @values.fetch("standalone")
  end

  def render(error: nil, chart: CHART)
    @docs = []
    output, err, status = Open3.capture3("helm", "template", "ui", chart, "-n", "console",
                                         "-f", "-", stdin_data: @values.to_json)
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

  def pod(name)
    deployment = objects("Deployment").find { |r| r.dig("metadata", "name") == name }
    refute_nil deployment, "Missing deployment #{name}"
    deployment.dig("spec", "template", "spec")
  end

  def config
    JSON.parse(objects("ConfigMap").fetch(0).dig("data", "config.json"))
  end

  def test_standalone
    render
    assert_equal 3, objects("Deployment").size
    assert_equal 2, objects("Service").size
    assert_empty objects("Secret")
    refute pod("ui").fetch("automountServiceAccountToken")
    ui = pod("ui").fetch("containers").first
    assert_equal @values["image"], ui["image"]
    env = ui["env"].to_h { |e| [e["name"], e["value"] || e["valueFrom"]] }
    assert_equal "private-cloud", env["CONSOLE_DEPLOYMENT_MODE"]
    assert_equal "urn:sn:cloud:example", env["AUTH0_AUDIENCE"]
    assert_equal "http://ui-private-cloud-api-server:8080", env["CLOUD_API_BASE_URL"]
    assert_equal @values["workloadApiBaseUrl"], env["CLOUD_API_WORKLOAD_BASE_URL"]
    assert_equal "AUTH_SECRET", env.dig("AUTH_SECRET", "secretKeyRef", "key")
    refute env.key?("AUTH0_CLIENT_SECRET")
    reader = pod("ui-private-cloud-api-server")
    assert_equal %w[-org=example -instance=default -namespaces=east,west], reader["containers"].first["args"]
    name = objects("ConfigMap").first.dig("metadata", "name")
    writer = pod(name)
    assert_equal ["-route-controller=mesh/#{name}"], writer["containers"].first["args"]
    refute_equal reader["serviceAccountName"], writer["serviceAccountName"]
    assert_equal [{"name"=>"ROUTE_ADMISSION_POLICY","value"=>"false"}], writer["containers"].first["env"]
    [reader,writer].each do |p|
      c = p["containers"].first
      assert_equal @api["apiServerImage"], c["image"]
      assert c.dig("securityContext","readOnlyRootFilesystem")
      tmp = c.fetch("volumeMounts").find { |v| v["mountPath"] == "/tmp" && !v["readOnly"] }
      assert p.fetch("volumes").any? { |v| v["name"] == tmp.fetch("name") && v["emptyDir"] }
    end
    objects("Deployment").each do |d|
      assert_equal @values["imagePullSecrets"], d.dig("spec","template","spec","imagePullSecrets")
    end
    expected = %w[east west].map { |ns| {"namespace"=>ns,"org"=>"example","standalone"=>true,"pulsarClusters"=>"*"} }
    assert_equal expected, config["scopes"]
    assert_empty objects("VirtualService")
    assert_empty objects("EnvoyFilter")
    assert_empty objects("ValidatingAdmissionPolicy")
    assert_empty objects("ValidatingAdmissionPolicyBinding")
  end

  def test_permissions
    render
    assert_empty objects("ClusterRole") + objects("ClusterRoleBinding")
    writer = objects("ConfigMap").first.dig("metadata","name")
    roles = objects("Role")
    assert_equal 5, roles.size
    assert_equal roles.size, objects("RoleBinding").size
    roles.each do |role|
      ns, name = role["metadata"].values_at("namespace","name")
      binding = objects("RoleBinding").find { |b| b["metadata"].values_at("namespace","name") == [ns,name] }
      refute_nil binding
      assert_equal ["Role",name], binding["roleRef"].values_at("kind","name")
      sa = name == writer ? writer : "ui-private-cloud-api-server"
      assert_equal [{"name"=>sa,"kind"=>"ServiceAccount","namespace"=>"console"}], binding["subjects"]
      grants = role["rules"].flat_map { |r| r["resources"].product(r["verbs"], [r["resourceNames"]]) }
      if ns == "mesh"
        assert_equal writer, name
        expected = [["configmaps","get",[writer]],["virtualservices","create",nil]]
        expected += ["virtualservices"].product(%w[get update delete], [[writer]])
      else
        assert_includes %w[east west], ns
        resources = name == writer ? %w[pulsarbrokers services] : %w[identitypools oidcproviders pulsarbrokers rolebindings roles]
        expected = resources.product(%w[list watch], [nil])
      end
      assert_equal expected.sort, grants.sort
    end
  end

  def test_external_proxy
    @api.delete("namespaces")
    @values["workloadProxy"] = {"manageRoutes"=>false}
    render
    assert_equal 2, objects("Deployment").size
    assert_empty objects("ConfigMap")
    assert_equal ["console"], objects("Role").map { |r| r.dig("metadata","namespace") }
    assert_includes pod("ui-private-cloud-api-server")["containers"].first["args"], "-namespaces=console"
    @values["workloadProxy"]["routeAdmissionPolicy"] = true
    render(error: "routeAdmissionPolicy")
  end

  def test_route_warnings
    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(CHART, "."), dir)
      File.write(File.join(dir, "templates/test-notes.yaml"), <<~TPL)
        apiVersion: v1
        kind: ConfigMap
        metadata: {name: test-notes}
        data:
          notes: {{ include (print $.Template.BasePath "/NOTES.txt") . | quote }}
      TPL
      notes = lambda do
        render(chart: dir)
        resource = objects("ConfigMap").find { |o| o.dig("metadata", "name") == "test-notes" }
        refute_nil resource
        resource.fetch("data").fetch("notes")
      end
      output = notes.call
      assert_includes output, "WARNING: workloadProxy.routeAdmissionPolicy"
      assert_includes output, "gateway namespace mesh"
      assert_includes output, "workloadProxy.jwtIssuerHosts"
      @proxy["routeAdmissionPolicy"] = true
      refute_includes notes.call, "WARNING: workloadProxy.routeAdmissionPolicy"
      @values["workloadProxy"] = {"manageRoutes"=>false}
      refute_includes notes.call, "get virtualservice"
    end
  end

  def test_admission_opt_in
    @proxy["routeAdmissionPolicy"] = true
    render
    name = objects("ConfigMap").first.dig("metadata","name")
    assert_equal [{"name"=>"ROUTE_ADMISSION_POLICY","value"=>"true"}], pod(name)["containers"].first["env"]
    policy = objects("ValidatingAdmissionPolicy").fetch(0).fetch("spec")
    assert_equal "request.userInfo.username == 'system:serviceaccount:console:#{name}'", policy.dig("matchConditions",0,"expression")
    assert_equal ["request.namespace == 'mesh' && object.metadata.name == '#{name}'",
                  "object.spec.hosts == ['proxy.example.org'] && object.spec.gateways == ['mesh/workloads']"],
                 policy["validations"].map { |v| v["expression"] }
    assert_equal ["Deny"], objects("ValidatingAdmissionPolicyBinding").first.dig("spec","validationActions")
  end

  def test_discovery_and_jwt
    @proxy["discovery"] = [{"namespace"=>"east","kafkaAdmin"=>"*","schemaRegistry"=>["events"]}]
    render(error: "jwtIssuerHosts")
    @proxy["jwtIssuerHosts"] = {"auth"=>"tenant.example.org"}
    @values["gatewaySelector"] = {"istio"=>"gateway"}
    render
    assert_equal "*", config["scopes"][0]["kafkaAdmin"]
    assert_equal ["events"], config["scopes"][0]["schemaRegistry"]
    assert_equal ["*","*"], config["scopes"].map { |s| s["pulsarClusters"] }
    refute config["scopes"][1].key?("kafkaAdmin")
    patches = objects("EnvoyFilter").fetch(0).dig("spec","configPatches")
    filter = patches.find { |p| p["applyTo"] == "HTTP_FILTER" }.dig("patch","value","typed_config")
    assert_equal ["urn:sn:cloud:example"], filter.dig("providers","auth","audiences")
    assert_equal %w[/kafka-admin/example /sr-admin/example], filter["rules"].map { |r| r.dig("match","path_separated_prefix") }.sort
    @proxy["discovery"].first["namespace"] = "outside"
    render(error: "namespace")
  end

  def test_only_installation_settings
    @values["cloudApiBaseUrl"] = "https://unexpected.example.org"
    render(error: "cloudApiBaseUrl")
    @values.delete("cloudApiBaseUrl")
    @api["enabled"] = false
    render(error: "enabled")
    @api.delete("enabled")
    @api.delete("org")
    render(error: "org")
    @api["org"] = "example"
    @proxy["discovery"] = [{"namespace"=>"east","org"=>"other"}]
    render(error: "standalone.org")
    @proxy["discovery"] = [{"namespace"=>"east","pulsarClusters"=>["partial"]}]
    render(error: "pulsarClusters")
    @proxy["discovery"] = [{"namespace"=>"east"}] * 2
    render(error: "Duplicate discovery namespace")
  end

  def test_images
    @values["image"] = "docker.io/streamnative/sn-console:latest"
    render(error: "image")
    @values["image"] = "mirror.example.org:5000/console@sha256:" + "a" * 64
    render(error: "imageMirror")
    @values["imageMirror"] = "mirror.example.org"
    render(error: "imageMirror")
    @values["imageMirror"] = "mirror.example.org:5000"
    render
    assert_equal @values["image"], pod("ui")["containers"].first["image"]
    @api["apiServerImage"] = "mirror.example.org:5001/api@sha256:" + "b" * 64
    render(error: "imageMirror")
  end

  def test_release_and_candidate_images_can_be_selected_independently
    ui_rc = "docker.io/snstage/sn-console@sha256:" + "c" * 64
    api_rc = "docker.io/snstage/private-cloud-api-server@sha256:" + "d" * 64
    [@values["image"], ui_rc].product([@api["apiServerImage"], api_rc]).each do |ui, api|
      @values["image"] = ui
      @api["apiServerImage"] = api
      render
      images = objects("Deployment").flat_map { |d| d.dig("spec", "template", "spec", "containers") }
                                   .to_h { |c| [c["name"], c["image"]] }
      assert_equal ui, images.fetch("console")
      assert_equal api, images.fetch("private-cloud-api-server")
      assert_equal api, images.fetch("route-controller")
    end
  end

  def test_candidate_repository_and_digest_are_restricted
    digest = "@sha256:" + "c" * 64
    ui = "docker.io/snstage/sn-console"
    api = "docker.io/snstage/private-cloud-api-server"
    [[@values, "image", ui, api], [@api, "apiServerImage", api, ui]].each do |values, key, repo, other|
      original = values.fetch(key)
      values[key] = repo + ":latest"
      render(error: key)
      values[key] = repo + digest.chop
      render(error: key)
      [other, repo + "-other", repo + "/other", "docker.io/snstage/other"].each do |invalid|
        values[key] = invalid + digest
        render(error: "imageMirror")
      end
      # A host-level mirror must not widen the staging exception.
      @values["imageMirror"] = "docker.io"
      values[key] = other + digest
      render(error: "imageMirror")
      @values.delete("imageMirror")
      values[key] = original
    end
  end

  def test_gateway_and_ingress
    @values["ingress"] = {"enabled"=>true, "className"=>"nginx", "tlsSecretName"=>"ui-tls"}
    render
    assert_equal "console.example.org", objects("Ingress").first.dig("spec","rules",0,"host")
    @values["consoleGateway"] = {"enabled"=>true,"credentialName"=>"ui-tls"}
    @values["gatewaySelector"] = {"istio"=>"ingress"}
    render(error: "either consoleGateway or ingress")
    @values.delete("ingress")
    @proxy["gateway"].merge!("create"=>true,"credentialName"=>"proxy-tls")
    render
    assert_equal 2, objects("Gateway").size
    assert_equal ["console.example.org"], objects("VirtualService").first.dig("spec","hosts")
    @values.delete("gatewaySelector")
    render(error: "gatewaySelector")
  end

  def test_implicit_discovery_with_issuers_and_same_namespace_rbac
    @proxy["gateway"]["namespace"] = "east"
    @proxy["jwtIssuerHosts"] = {"auth"=>"tenant.example.org"}
    @values["gatewaySelector"] = {"istio"=>"ingress"}
    render
    config.fetch("scopes").each do |scope|
      assert_equal ["*","*","*"], scope.values_at("pulsarClusters","kafkaAdmin","schemaRegistry")
    end
    writer = objects("ConfigMap").first.dig("metadata","name")
    roles = objects("Role").select { |r| r.dig("metadata","name") == writer }
    assert_equal %w[east west], roles.map { |r| r.dig("metadata","namespace") }.sort
    roles.each do |r|
      resources = r.fetch("rules").flat_map { |rule| rule["resources"] }
      assert_equal (r.dig("metadata","namespace") == "east"), resources.include?("virtualservices")
      assert_includes resources, "kafkarestproxies"
      assert_includes resources, "snschemaregistries"
    end
    @proxy["discovery"] = [{"namespace"=>"east","pulsarClusters"=>"*","pulsarAuthorities"=>{"orders"=>"broker.example.org"}}]
    render
    assert_empty objects("EnvoyFilter")
    assert_equal "broker.example.org", config["scopes"].first.dig("pulsarAuthorities","orders")
  end
end
