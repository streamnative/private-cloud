{{- define "sn-console.kafkaJWT" -}}
{{- $proxy := .proxy }}
{{- $prefix := include "sn-console.proxyName" . }}
apiVersion: networking.istio.io/v1alpha3
kind: EnvoyFilter
metadata:
  name: {{ $prefix }}-kafka-jwt
  namespace: {{ $proxy.ingressNamespace }}
spec:
  workloadSelector:
    labels:
      {{- include "sn-console.gatewaySelector" $ | nindent 6 }}
  configPatches:
    {{- range $provider, $host := $proxy.jwtIssuerHosts }}
    - applyTo: CLUSTER
      match:
        context: GATEWAY
      patch:
        operation: ADD
        value:
          name: {{ printf "%s-%s-jwks" $prefix $provider | quote }}
          type: STRICT_DNS
          connect_timeout: 5s
          dns_lookup_family: V4_ONLY
          load_assignment:
            cluster_name: {{ printf "%s-%s-jwks" $prefix $provider | quote }}
            endpoints:
              - lb_endpoints:
                  - endpoint:
                      address:
                        socket_address:
                          address: {{ $host | quote }}
                          port_value: 443
          transport_socket:
            name: envoy.transport_sockets.tls
            typed_config:
              '@type': type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext
              sni: {{ $host | quote }}
              common_tls_context:
                validation_context:
                  trusted_ca:
                    filename: /etc/ssl/certs/ca-certificates.crt
                  match_typed_subject_alt_names:
                    - san_type: DNS
                      matcher:
                        exact: {{ $host | quote }}
    {{- end }}
    - applyTo: HTTP_FILTER
      match:
        context: GATEWAY
        listener:
          filterChain:
            sni: {{ include "sn-console.proxyHost" . | quote }}
            filter:
              name: envoy.filters.network.http_connection_manager
              subFilter:
                name: envoy.filters.http.jwt_authn
      patch:
        operation: INSERT_BEFORE
        value:
          name: {{ $prefix }}.kafka-jwt
          typed_config:
            '@type': type.googleapis.com/envoy.extensions.filters.http.jwt_authn.v3.JwtAuthentication
            providers:
              {{- range $provider, $host := $proxy.jwtIssuerHosts }}
              {{ $provider | quote }}:
                issuer: https://{{ $host }}/
                audiences: {{ list (include "sn-console.auth0Audience" $) | toJson }}
                remote_jwks:
                  http_uri:
                    uri: https://{{ $host }}/.well-known/jwks.json
                    cluster: {{ printf "%s-%s-jwks" $prefix $provider | quote }}
                    timeout: 5s
                  cache_duration: 300s
                from_headers:
                  - name: Authorization
                    value_prefix: 'Bearer '
                  - name: Sec-WebSocket-Protocol
                    value_prefix: 'sn-auth.'
                forward: true
                payload_in_metadata: payload
                clear_route_cache: true
              {{- end }}
            # Istio's claim-based VirtualService matches consume verified JWT metadata.
            # Missing credentials reach the local 403 rule, except for OPTIONS.
            rules:
              {{- range $path := keys .jwtPaths | sortAlpha }}
              - match:
                  path_separated_prefix: {{ $path | quote }}
                requires:
                  allow_missing: {}
              {{- end }}
{{- end -}}
