//// Check the exported values against the underlying HTTP method type.

import dream_http_client/client.{
  connect, delete, get, get_method, head, method, new, options, patch, post, put,
  trace,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/http.{Connect, Delete, Get, Head, Options, Patch, Post, Put, Trace}

pub fn tests() -> TestSuite {
  describe("Standard HTTP methods", [
    it("select GET from the client module", fn() {
      // Arrange
      let request = new() |> method(Post)
      // Act
      let actual = request |> method(get) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Get)
      |> or_fail_with("Expected the standard GET method")
    }),
    it("select POST from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(post) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Post)
      |> or_fail_with("Expected the standard POST method")
    }),
    it("select PATCH from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(patch) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Patch)
      |> or_fail_with("Expected the standard PATCH method")
    }),
    it("select PUT from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(put) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Put)
      |> or_fail_with("Expected the standard PUT method")
    }),
    it("select DELETE from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(delete) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Delete)
      |> or_fail_with("Expected the standard DELETE method")
    }),
    it("select HEAD from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(head) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Head)
      |> or_fail_with("Expected the standard HEAD method")
    }),
    it("select OPTIONS from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(options) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Options)
      |> or_fail_with("Expected the standard OPTIONS method")
    }),
    it("select TRACE from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(trace) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Trace)
      |> or_fail_with("Expected the standard TRACE method")
    }),
    it("select CONNECT from the client module", fn() {
      // Arrange
      let request = new() |> method(Get)
      // Act
      let actual = request |> method(connect) |> get_method
      // Assert
      actual
      |> should
      |> be_equal(Connect)
      |> or_fail_with("Expected the standard CONNECT method")
    }),
  ])
}
