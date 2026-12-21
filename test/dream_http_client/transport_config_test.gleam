import dream_http_client/client.{
  LogDebug, LogError, LogInfo, LogNone, LogWarning, get_closing_timeout,
  get_default_certificate_authority_file, get_default_connect_timeout,
  get_domain_lookup_timeout, get_idle_timeout,
  get_initial_connection_window_size, get_initial_stream_window_size,
  get_keepalive, get_keepalive_tolerance, get_log_level,
  get_max_concurrent_streams, get_max_connections, get_tls_handshake_timeout,
  keepalive, set_closing_timeout, set_default_certificate_authority_file,
  set_default_connect_timeout, set_domain_lookup_timeout, set_idle_timeout,
  set_initial_connection_window_size, set_initial_stream_window_size,
  set_keepalive_tolerance, set_log_level, set_max_concurrent_streams,
  set_max_connections, set_tls_handshake_timeout, transport_config,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import gleam/option.{None, Some}
import gleam/string.{inspect}

pub fn tests() -> TestSuite {
  describe("client transport config", [
    group("defaults", [
      it("get_max_connections returns 50 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_max_connections(config)

        // Assert
        value
        |> should
        |> be_equal(50)
        |> or_fail_with("Default max_connections should be 50")
      }),
      it("get_idle_timeout returns 60_000 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_idle_timeout(config)

        // Assert
        value
        |> should
        |> be_equal(60_000)
        |> or_fail_with("Default idle_timeout should be 60_000")
      }),
      it("get_default_connect_timeout returns 15_000 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_default_connect_timeout(config)

        // Assert
        value
        |> should
        |> be_equal(15_000)
        |> or_fail_with("Default default_connect_timeout should be 15_000")
      }),
      it("get_domain_lookup_timeout returns 5000 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_domain_lookup_timeout(config)

        // Assert
        value
        |> should
        |> be_equal(5000)
        |> or_fail_with("Default domain_lookup_timeout should be 5000")
      }),
      it("get_tls_handshake_timeout returns 10_000 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_tls_handshake_timeout(config)

        // Assert
        value
        |> should
        |> be_equal(10_000)
        |> or_fail_with("Default tls_handshake_timeout should be 10_000")
      }),
      it("get_keepalive returns 30_000 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_keepalive(config)

        // Assert
        value
        |> should
        |> be_equal(30_000)
        |> or_fail_with("Default keepalive should be 30_000")
      }),
      it("get_keepalive_tolerance returns 3 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_keepalive_tolerance(config)

        // Assert
        value
        |> should
        |> be_equal(3)
        |> or_fail_with("Default keepalive_tolerance should be 3")
      }),
      it("get_max_concurrent_streams returns 100 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_max_concurrent_streams(config)

        // Assert
        value
        |> should
        |> be_equal(100)
        |> or_fail_with("Default max_concurrent_streams should be 100")
      }),
      it("get_initial_connection_window_size returns 65_535 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_initial_connection_window_size(config)

        // Assert
        value
        |> should
        |> be_equal(65_535)
        |> or_fail_with(
          "Default initial_connection_window_size should be 65_535",
        )
      }),
      it("get_initial_stream_window_size returns 65_535 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_initial_stream_window_size(config)

        // Assert
        value
        |> should
        |> be_equal(65_535)
        |> or_fail_with("Default initial_stream_window_size should be 65_535")
      }),
      it("get_closing_timeout returns 15_000 by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_closing_timeout(config)

        // Assert
        value
        |> should
        |> be_equal(15_000)
        |> or_fail_with("Default closing_timeout should be 15_000")
      }),
      it("get_log_level returns LogWarning by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_log_level(config)

        // Assert
        value
        |> should
        |> be_equal(LogWarning)
        |> or_fail_with("Default log_level should be LogWarning")
      }),
      it("get_default_certificate_authority_file returns None by default", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = get_default_certificate_authority_file(config)

        // Assert
        value
        |> should
        |> be_equal(None)
        |> or_fail_with(
          "Default default_certificate_authority_file should be None",
        )
      }),
    ]),
    group("setters", [
      it("max_connections sets the value to 200", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_max_connections(config, 200) |> get_max_connections

        // Assert
        value
        |> should
        |> be_equal(200)
        |> or_fail_with("max_connections should store 200")
      }),
      it("idle_timeout sets the value to 120_000", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_idle_timeout(config, 120_000) |> get_idle_timeout

        // Assert
        value
        |> should
        |> be_equal(120_000)
        |> or_fail_with("idle_timeout should store 120_000")
      }),
      it("default_connect_timeout sets the value to 30_000", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_default_connect_timeout(config, 30_000)
          |> get_default_connect_timeout

        // Assert
        value
        |> should
        |> be_equal(30_000)
        |> or_fail_with("default_connect_timeout should store 30_000")
      }),
      it("domain_lookup_timeout sets the value to 10_000", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_domain_lookup_timeout(config, 10_000)
          |> get_domain_lookup_timeout

        // Assert
        value
        |> should
        |> be_equal(10_000)
        |> or_fail_with("domain_lookup_timeout should store 10_000")
      }),
      it("tls_handshake_timeout sets the value to 20_000", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_tls_handshake_timeout(config, 20_000)
          |> get_tls_handshake_timeout

        // Assert
        value
        |> should
        |> be_equal(20_000)
        |> or_fail_with("tls_handshake_timeout should store 20_000")
      }),
      it("keepalive sets the value to 60_000", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = keepalive(config, 60_000) |> get_keepalive

        // Assert
        value
        |> should
        |> be_equal(60_000)
        |> or_fail_with("keepalive should store 60_000")
      }),
      it("keepalive_tolerance sets the value to 5", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_keepalive_tolerance(config, 5)
          |> get_keepalive_tolerance

        // Assert
        value
        |> should
        |> be_equal(5)
        |> or_fail_with("keepalive_tolerance should store 5")
      }),
      it("max_concurrent_streams sets the value to 500", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_max_concurrent_streams(config, 500)
          |> get_max_concurrent_streams

        // Assert
        value
        |> should
        |> be_equal(500)
        |> or_fail_with("max_concurrent_streams should store 500")
      }),
      it("initial_connection_window_size sets the value to 131_070", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_initial_connection_window_size(config, 131_070)
          |> get_initial_connection_window_size

        // Assert
        value
        |> should
        |> be_equal(131_070)
        |> or_fail_with("initial_connection_window_size should store 131_070")
      }),
      it("initial_stream_window_size sets the value to 131_070", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_initial_stream_window_size(config, 131_070)
          |> get_initial_stream_window_size

        // Assert
        value
        |> should
        |> be_equal(131_070)
        |> or_fail_with("initial_stream_window_size should store 131_070")
      }),
      it("closing_timeout sets the value to 30_000", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_closing_timeout(config, 30_000) |> get_closing_timeout

        // Assert
        value
        |> should
        |> be_equal(30_000)
        |> or_fail_with("closing_timeout should store 30_000")
      }),
      it("log_level sets the value to LogWarning", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_log_level(config, LogWarning) |> get_log_level

        // Assert
        value
        |> should
        |> be_equal(LogWarning)
        |> or_fail_with("log_level should store LogWarning")
      }),
      it(
        "default_certificate_authority_file sets the value to Some(/etc/ssl/ca.pem)",
        fn() {
          // Arrange
          let config = transport_config()

          // Act
          let value =
            set_default_certificate_authority_file(config, "/etc/ssl/ca.pem")
            |> get_default_certificate_authority_file

          // Assert
          value
          |> should
          |> be_equal(Some("/etc/ssl/ca.pem"))
          |> or_fail_with(
            "default_certificate_authority_file should store Some(/etc/ssl/ca.pem)",
          )
        },
      ),
      it("max_connections accepts 1", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_max_connections(config, 1) |> get_max_connections

        // Assert
        value
        |> should
        |> be_equal(1)
        |> or_fail_with("max_connections should store 1")
      }),
      it("keepalive_tolerance accepts 0", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_keepalive_tolerance(config, 0)
          |> get_keepalive_tolerance

        // Assert
        value
        |> should
        |> be_equal(0)
        |> or_fail_with("keepalive_tolerance should store 0")
      }),
      it("max_concurrent_streams accepts 1", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value =
          set_max_concurrent_streams(config, 1)
          |> get_max_concurrent_streams

        // Assert
        value
        |> should
        |> be_equal(1)
        |> or_fail_with("max_concurrent_streams should store 1")
      }),
      it("log_level accepts LogDebug", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_log_level(config, LogDebug) |> get_log_level

        // Assert
        value
        |> should
        |> be_equal(LogDebug)
        |> or_fail_with("log_level should store LogDebug")
      }),
      it("log_level accepts LogInfo", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_log_level(config, LogInfo) |> get_log_level

        // Assert
        value
        |> should
        |> be_equal(LogInfo)
        |> or_fail_with("log_level should store LogInfo")
      }),
      it("log_level accepts LogError", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_log_level(config, LogError) |> get_log_level

        // Assert
        value
        |> should
        |> be_equal(LogError)
        |> or_fail_with("log_level should store LogError")
      }),
      it("log_level accepts LogNone", fn() {
        // Arrange
        let config = transport_config()

        // Act
        let value = set_log_level(config, LogNone) |> get_log_level

        // Assert
        value
        |> should
        |> be_equal(LogNone)
        |> or_fail_with("log_level should store LogNone")
      }),
    ]),
    group("builder chain", [
      it("keeps every value of a full chain", fn() {
        // Arrange
        let config =
          transport_config()
          |> set_max_connections(200)
          |> set_idle_timeout(120_000)
          |> set_default_connect_timeout(30_000)
          |> set_domain_lookup_timeout(10_000)
          |> set_tls_handshake_timeout(20_000)
          |> keepalive(60_000)
          |> set_keepalive_tolerance(5)
          |> set_max_concurrent_streams(500)
          |> set_initial_connection_window_size(131_070)
          |> set_initial_stream_window_size(131_070)
          |> set_closing_timeout(30_000)
          |> set_log_level(LogWarning)
          |> set_default_certificate_authority_file("/etc/ssl/ca.pem")

        // Act
        let values = [
          inspect(get_max_connections(config)),
          inspect(get_idle_timeout(config)),
          inspect(get_default_connect_timeout(config)),
          inspect(get_domain_lookup_timeout(config)),
          inspect(get_tls_handshake_timeout(config)),
          inspect(get_keepalive(config)),
          inspect(get_keepalive_tolerance(config)),
          inspect(get_max_concurrent_streams(config)),
          inspect(get_initial_connection_window_size(config)),
          inspect(get_initial_stream_window_size(config)),
          inspect(get_closing_timeout(config)),
          inspect(get_log_level(config)),
          inspect(get_default_certificate_authority_file(config)),
        ]

        // Assert
        values
        |> should
        |> be_equal([
          inspect(200),
          inspect(120_000),
          inspect(30_000),
          inspect(10_000),
          inspect(20_000),
          inspect(60_000),
          inspect(5),
          inspect(500),
          inspect(131_070),
          inspect(131_070),
          inspect(30_000),
          inspect(LogWarning),
          inspect(Some("/etc/ssl/ca.pem")),
        ])
        |> or_fail_with("Every value of the chain should be kept")
      }),
    ]),
  ])
}
