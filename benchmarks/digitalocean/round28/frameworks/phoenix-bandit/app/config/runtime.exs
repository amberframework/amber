import Config

# Runtime configuration, read when the release boots (Phoenix deployment guide: secrets and
# ports come from the environment at runtime, not compile time). run.sh sets these variables.
if config_env() == :prod do
  port = String.to_integer(System.fetch_env!("PORT"))
  {:ok, ip} = System.get_env("BIND", "0.0.0.0") |> String.to_charlist() |> :inet.parse_address()

  listener =
    case System.get_env("R28_MODE", "tls") do
      "tls" ->
        # Bandit's own TLS (Thousand Island over :ssl): TLS 1.3 only, TLS_AES_128_GCM_SHA256
        # first and honored, X25519 first, TCP_NODELAY on every accepted socket.
        ciphers =
          Enum.map(
            ~w(TLS_AES_128_GCM_SHA256 TLS_CHACHA20_POLY1305_SHA256 TLS_AES_256_GCM_SHA384),
            &:ssl.str_to_suite(String.to_charlist(&1))
          )

        [
          http: false,
          https: [
            ip: ip,
            port: port,
            keyfile: System.fetch_env!("TLS_KEY"),
            certfile: System.fetch_env!("TLS_CERT"),
            thousand_island_options: [
              transport_options: [
                versions: [:"tlsv1.3"],
                ciphers: ciphers,
                honor_cipher_order: true,
                supported_groups: [:x25519, :secp256r1],
                nodelay: true
              ]
            ]
          ]
        ]

      "plain" ->
        [
          https: false,
          http: [ip: ip, port: port, thousand_island_options: [transport_options: [nodelay: true]]]
        ]

      other ->
        raise "R28_MODE must be tls or plain, got #{inspect(other)}"
    end

  config :phoenix_bench,
         PhoenixBenchWeb.Endpoint,
         [
           server: System.get_env("PHX_SERVER") == "true",
           url: [host: System.get_env("PHX_HOST", "localhost"), port: port, scheme: "https"],
           secret_key_base: System.fetch_env!("SECRET_KEY_BASE")
         ] ++ listener
end
