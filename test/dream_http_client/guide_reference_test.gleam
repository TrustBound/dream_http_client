//// Tests for the settings reference (docs/guides/settings-reference.md).
//// Each test reads the defaults with the getters and asserts the values
//// that the reference tables show.

import dream_http_client/client.{
  LogWarning, get_auto_redirect, get_body, get_certificate_authority_file,
  get_closing_timeout, get_connect_timeout,
  get_default_certificate_authority_file, get_default_connect_timeout,
  get_domain_lookup_timeout, get_headers, get_host, get_idle_timeout,
  get_initial_connection_window_size, get_initial_stream_window_size,
  get_keepalive, get_keepalive_tolerance, get_log_level,
  get_max_concurrent_streams, get_max_connections, get_method, get_path,
  get_pool, get_port, get_protocols, get_query, get_recorder, get_scheme,
  get_timeout, get_tls_handshake_timeout, transport_config,
}
import dream_http_client/recorder.{Record, mode, start}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/http.{Get, Https}
import gleam/option.{None, is_none}

pub fn tests() -> TestSuite {
  describe("settings reference", [
    it("record mode needs a directory", fn() {
      // Act
      let started =
        recorder.new()
        |> mode(Record)
        |> start()

      // Assert
      started
      |> should
      |> be_equal(Error("Recorder directory is required for record/playback"))
      |> or_fail_with("A recorder in record mode needs a directory")
    }),
    it("a new request has the defaults of the request table", fn() {
      // Arrange
      let request = client.new()

      // Act
      let defaults = #(
        get_method(request),
        get_scheme(request),
        get_host(request),
        get_port(request),
        get_path(request),
        get_query(request),
        get_headers(request),
        get_body(request),
      )

      // Assert
      defaults
      |> should
      |> be_equal(#(Get, Https, "localhost", None, "", None, [], <<>>))
      |> or_fail_with("The request table should match client.new()")
    }),
    it("a new request leaves the connection settings unset", fn() {
      // Arrange
      let request = client.new()

      // Act
      let unset = #(
        get_timeout(request),
        get_connect_timeout(request),
        get_auto_redirect(request),
        get_protocols(request),
        get_certificate_authority_file(request),
        get_pool(request),
        is_none(get_recorder(request)),
      )

      // Assert
      unset
      |> should
      |> be_equal(#(None, None, None, None, None, None, True))
      |> or_fail_with("Unset settings use the defaults of the table")
    }),
    it("transport_config has the defaults of the transport table", fn() {
      // Arrange
      let config = transport_config()

      // Act
      let defaults = #(
        get_max_connections(config),
        get_idle_timeout(config),
        get_default_connect_timeout(config),
        get_domain_lookup_timeout(config),
        get_tls_handshake_timeout(config),
        get_keepalive(config),
        get_keepalive_tolerance(config),
        get_max_concurrent_streams(config),
        get_initial_connection_window_size(config),
        get_initial_stream_window_size(config),
        get_closing_timeout(config),
        get_default_certificate_authority_file(config),
        get_log_level(config),
      )

      // Assert
      defaults
      |> should
      |> be_equal(#(
        50,
        60_000,
        15_000,
        5000,
        10_000,
        30_000,
        3,
        100,
        65_535,
        65_535,
        15_000,
        None,
        LogWarning,
      ))
      |> or_fail_with("The transport table should match transport_config()")
    }),
  ])
}
