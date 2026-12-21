import dream_mock_server/server.{start}
import dream_test/coverage.{json_path, minimum_percent, show_missing}
import dream_test/discover.{from_path, to_suites}
import dream_test/parallel.{ParallelConfig}
import dream_test/reporters/bdd.{color}
import dream_test/reporters/progress
import dream_test/runner.{
  add_suites_with_config, default_timeout_ms, exit_on_failure, progress_reporter,
  results_reporters, run,
}
import fixtures/mock_server.{port}
import fixtures/temp_directory.{root}
import simplifile.{create_directory_all, delete}

pub fn main() {
  // Start every run with no scratch recordings from an earlier run.
  let assert Ok(Nil) = create_directory_all(root)
  let assert Ok(Nil) = delete(root)

  // Every suite that sends a request talks to this local mock server, so
  // the tests need no network.
  let assert Ok(_handle) = start(port())

  let suites =
    discover.new()
    |> from_path("dream_http_client/**_test.gleam")
    |> to_suites()

  // These suites stop and start the application, so they run last and one
  // test at a time.
  let lifecycle_suites =
    discover.new()
    |> from_path("lifecycle/**_test.gleam")
    |> to_suites()

  runner.new(suites)
  |> add_suites_with_config(
    ParallelConfig(max_concurrency: 1, default_timeout_ms: 30_000),
    lifecycle_suites,
  )
  |> default_timeout_ms(30_000)
  |> progress_reporter(progress.new())
  |> results_reporters([bdd.new() |> color()])
  |> runner.coverage(
    coverage.new()
    |> show_missing()
    |> minimum_percent(100.0)
    |> json_path("build/coverage/coverage.json"),
  )
  |> exit_on_failure()
  |> run()
}
