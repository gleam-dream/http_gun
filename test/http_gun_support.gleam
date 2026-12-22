//// What the test modules share: the local peers of `http_gun_test_server`,
//// a configuration that may reach them, and fixture files.

import gleam/erlang/process
import gleam/http/request
import gleam/int
import gleam/result
import http_gun/cassette
import http_gun/config

/// The default configuration, allowed to reach a local test server.
pub fn local_config() -> config.Config {
  config.default() |> config.allow_loopback
}

/// A bodiless `GET /` to a local port.
pub fn req(port: Int) -> request.Request(BitArray) {
  let assert Ok(req) =
    request.to("http://localhost:" <> int.to_string(port) <> "/")
  request.set_body(req, <<>>)
}

/// Read a cassette's text and write it again.
pub fn convert(
  text: String,
  max_bytes: Int,
) -> Result(String, cassette.CassetteError) {
  cassette.parse(text, max_bytes) |> result.map(cassette.encode)
}

@external(erlang, "http_gun_test_server", "start")
pub fn start() -> Int

@external(erlang, "http_gun_test_server", "serve")
pub fn serve(response: BitArray) -> Int

@external(erlang, "http_gun_test_server", "persistent")
pub fn persistent() -> Int

@external(erlang, "http_gun_test_server", "controlled")
pub fn controlled() -> #(Int, process.Pid)

@external(erlang, "http_gun_test_server", "gated")
pub fn gated() -> #(Int, process.Pid)

@external(erlang, "http_gun_test_server", "await_request")
pub fn await_request(server: process.Pid) -> Nil

@external(erlang, "http_gun_test_server", "send_control")
pub fn send_control(server: process.Pid, bytes: BitArray) -> Nil

@external(erlang, "http_gun_test_server", "await_closed")
pub fn await_closed(server: process.Pid) -> Bool

@external(erlang, "http_gun_test_server", "temp_path")
pub fn temp_path() -> String

@external(erlang, "http_gun_test_server", "remove_fixture")
pub fn remove_fixture(path: String) -> Nil
