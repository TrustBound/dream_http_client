//// File I/O for recordings
////
//// Handles loading and saving recording files to/from the filesystem.

import dream_errors.{Failed}
import dream_http_client/matching.{type MatchKey}
import dream_http_client/recording.{
  type RecordedRequest, type Recording, RecordingFile, encode_recording_file,
  format_json_error, parse_recording_file,
}
import gleam/bit_array.{base16_encode, from_string}
import gleam/crypto.{Sha256, hash}
import gleam/http.{
  type Method, Connect, Delete, Get, Head, Options, Other, Patch, Post, Put,
  Trace,
}
import gleam/json.{type DecodeError, to_string}
import gleam/list.{filter, first, try_each, try_map}
import gleam/result.{map_error, try}
import gleam/string.{
  ends_with, inspect, join, length, lowercase, replace, slice, to_graphemes,
  uppercase,
}
import simplifile.{
  type FileError, Enoent, create_directory_all, read, read_directory,
}

/// A filesystem or codec failure associated with one recording path.
pub type StorageError {
  /// The directory could not be enumerated.
  DirectoryReadFailed(path: String, reason: FileError)
  /// The target directory could not be created.
  DirectoryCreateFailed(path: String, reason: FileError)
  /// The file could not be read.
  FileReadFailed(path: String, reason: FileError)
  /// The file is not a valid recording. The JSON decoder keeps the field path.
  RecordingDecodeFailed(path: String, reason: DecodeError)
  /// The file was valid JSON but contained no recording.
  EmptyRecording(path: String)
  /// The native atomic write failed before replacing the recording.
  FileWriteFailed(path: String, reason: String)
  /// The old recording could not be removed before replacement.
  FileDeleteFailed(path: String, reason: FileError)
}

/// Load recordings from a directory
///
/// Scans the directory for all `.json` files and loads them as individual recordings.
/// This function is used internally by the recorder when starting in Playback mode, but
/// can also be called directly to inspect or manipulate recordings.
///
/// ## Parameters
///
/// - `directory`: The directory containing individual recording files
///
/// ## Returns
///
/// - `Ok(List(Recording))`: Successfully loaded recordings (empty list if directory doesn't exist)
/// - `Error(StorageError)` if directory exists but files cannot be read or decoded
///
/// ## Examples
///
/// ### Load recordings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_storage_load.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/storage.{format_storage_error, load_recordings}
/// import gleam/int.{to_string}
/// import gleam/list.{length}
///
/// pub fn describe_recordings(mocks_directory: String) -> String {
///   // Load recordings for inspection
///   case load_recordings(mocks_directory) {
///     Ok(recordings) ->
///       "Loaded " <> to_string(length(recordings)) <> " recordings"
///     Error(reason) -> "Failed to load: " <> format_storage_error(reason)
///   }
/// }
/// ```
///
/// ## Notes
///
/// - Returns an empty list (not an error) if the directory doesn't exist
/// - This is the expected behavior for Playback mode when no recordings have been created yet
/// - Each file contains a single recording in the versioned JSON format
pub fn load_recordings(
  directory: String,
) -> Result(List(Recording), StorageError) {
  load_recording_files(directory) |> result.map(list.map(_, get_recording))
}

/// Load every recording of a directory with the path of its file.
///
/// The recorder uses it in Record mode to find the files of a request
/// that it records again. The errors are those of `load_recordings`.
///
/// ## Example
///
/// ### List the paths of the stored exchanges <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_load_recording_files.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/storage.{type StorageError, load_recording_files}
/// import gleam/list.{map}
/// import gleam/result
///
/// pub fn load_paths(directory: String) -> Result(List(String), StorageError) {
///   use files <- result.map(load_recording_files(directory))
///   map(files, fn(file) { file.0 })
/// }
/// ```
pub fn load_recording_files(
  directory: String,
) -> Result(List(#(String, Recording)), StorageError) {
  case read_directory(directory) {
    Ok(files) -> load_files(files, directory)
    Error(Enoent) -> Ok([])
    Error(reason) -> Error(DirectoryReadFailed(directory, reason))
  }
}

/// Save a single recording immediately to its own file
///
/// Writes a single recording to an individual file.
///
/// The file name has human-readable parts (method, host and path) and a
/// hash of the **match key**. The name does not depend on the response, so
/// a request keeps its file name, and a new recording of the same key
/// replaces the file.
///
/// ## Parameters
///
/// - `directory`: The directory where the recording file will be written
/// - `rec`: The recording to save
/// - `key`: The match key string for this request (should match the recorder's key function)
///
/// ## Returns
///
/// - `Ok(Nil)`: Successfully saved the recording
/// - `Error(StorageError)` if directory creation or file write fails
///
/// ## Examples
///
/// ### Save one recording <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_storage_save_one.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recording.{type Recording}
/// import dream_http_client/storage.{
///   format_storage_error, save_recording_immediately,
/// }
///
/// pub fn save_one(mocks_directory: String, recorded: Recording) -> String {
///   // Compute the key with the same key policy you use for playback
///   let key_fn = get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   )
///   let key = key_fn(recorded.request)
///
///   case save_recording_immediately(mocks_directory, recorded, key) {
///     Ok(_) -> "Saved recording"
///     Error(reason) -> "Failed to save: " <> format_storage_error(reason)
///   }
/// }
/// ```
///
/// ## Notes
///
/// - Each recording is saved to its own file for O(1) write performance
/// - File names have human-readable parts (method, host, path) and a hash of the key
/// - A file with the same name is replaced
/// - Concurrent tests can record safely without file contention
pub fn save_recording_immediately(
  directory: String,
  rec: Recording,
  key: String,
) -> Result(Nil, StorageError) {
  use Nil <- try(
    create_directory_all(directory)
    |> map_error(DirectoryCreateFailed(directory, _)),
  )
  let file = RecordingFile(version: "1.0", entries: [rec])
  let text = file |> encode_recording_file |> to_string
  let path = directory <> "/" <> build_filename(rec.request, key)
  save_atomically(path, text) |> map_error(FileWriteFailed(path, _))
}

/// Save multiple recordings to individual files
///
/// Writes each recording to its own file in the directory. Creates the directory if it
/// doesn't exist. Each file is named based on the request signature for easy identification.
///
/// ## Parameters
///
/// - `directory`: The directory where recording files will be written
/// - `recordings`: List of recordings to save
/// - `key_fn`: Match key function used to compute each recording's key string
///
/// ## Returns
///
/// - `Ok(Nil)`: Successfully saved all recordings
/// - `Error(StorageError)` if directory creation or file write fails
///
/// ## Examples
///
/// ### Save many recordings <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_storage_save_many.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_http_client/matching.{get_request_key}
/// import dream_http_client/recording.{type Recording}
/// import dream_http_client/storage.{format_storage_error, save_recordings}
///
/// pub fn save_all(
///   mocks_directory: String,
///   recordings: List(Recording),
/// ) -> String {
///   let key_fn = get_request_key(
///     _,
///     method: True,
///     url: True,
///     headers: False,
///     body: False,
///   )
///
///   case save_recordings(mocks_directory, recordings, key_fn) {
///     Ok(_) -> "Saved recordings successfully"
///     Error(reason) -> "Failed to save: " <> format_storage_error(reason)
///   }
/// }
/// ```
///
/// ## Notes
///
/// - Directory is created automatically if it doesn't exist
/// - Each recording is saved to its own file (no file contention)
/// - Existing files with the same name are overwritten, so of two recordings
///   with the same key, the last one stays
pub fn save_recordings(
  directory: String,
  recordings: List(Recording),
  key_fn: MatchKey,
) -> Result(Nil, StorageError) {
  use Nil <- try(
    create_directory_all(directory)
    |> map_error(DirectoryCreateFailed(directory, _)),
  )
  try_each(recordings, save_entry(_, directory, key_fn))
}

/// Render one storage error for a log or command line.
///
/// ## Example
///
/// ### Keep the StorageError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_storage_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Failed}
/// import dream_http_client/storage.{
///   EmptyRecording, format_storage_error, storage_error_to_error,
/// }
///
/// pub fn check_storage_error_to_error() -> Bool {
///   let cause = EmptyRecording("empty.json")
///   storage_error_to_error(cause) == Failed(format_storage_error(cause), cause)
/// }
/// ```
pub fn format_storage_error(error: StorageError) -> String {
  case error {
    DirectoryReadFailed(path, reason) ->
      "Failed to read directory " <> path <> ": " <> inspect(reason)
    DirectoryCreateFailed(path, reason) ->
      "Failed to create directory " <> path <> ": " <> inspect(reason)
    FileReadFailed(path, reason) ->
      "Failed to read " <> path <> ": " <> inspect(reason)
    RecordingDecodeFailed(path, reason) ->
      "Failed to decode " <> path <> ": " <> format_json_error(reason)
    EmptyRecording(path) -> "Recording file contains no entries: " <> path
    FileWriteFailed(path, reason) ->
      "Failed to write recording file " <> path <> ": " <> inspect(reason)
    FileDeleteFailed(path, reason) ->
      "Failed to remove recording file " <> path <> ": " <> inspect(reason)
  }
}

/// Keep the affected path and underlying file or JSON error when a storage operation fails.
///
/// ## Example
///
/// ### Keep the StorageError cause <a href="https://github.com/TrustBound/dream_http_client/blob/7.0.0/test/snippets/doc_storage_error_to_error.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{Failed}
/// import dream_http_client/storage.{
///   EmptyRecording, format_storage_error, storage_error_to_error,
/// }
///
/// pub fn check_storage_error_to_error() -> Bool {
///   let cause = EmptyRecording("empty.json")
///   storage_error_to_error(cause) == Failed(format_storage_error(cause), cause)
/// }
/// ```
pub fn storage_error_to_error(
  cause: StorageError,
) -> dream_errors.Error(StorageError) {
  Failed(format_storage_error(cause), cause)
}

/// Build the file name of a recording from its request and its key
///
/// Creates a file name with the format:
///
/// `{method}_{host}_{path}_{key_hash}.json`
///
/// - `key_hash` is the first 16 hex characters of the SHA-256 of the match
///   key, so one key always gets the same name
///
/// ## Examples
///
/// - `GET_localhost__text_7646ad0d38469745.json`
fn build_filename(request: RecordedRequest, key: String) -> String {
  // Build human-readable part from method + host + path
  let method_part = format_filename(method_to_string(request.method))
  let host_part = format_filename(request.host)
  let path_part =
    request.path
    |> replace("/", "_")
    |> format_filename()
    |> trim_string(50)

  // 16 hex characters (64 bits) keep two keys with the same method, host
  // and path apart.
  let key_hash = slice(create_hash(key), 0, 16)

  // Combine parts
  method_part
  <> "_"
  <> host_part
  <> "_"
  <> path_part
  <> "_"
  <> key_hash
  <> ".json"
}

fn method_to_string(method: Method) -> String {
  case method {
    Get -> "GET"
    Post -> "POST"
    Put -> "PUT"
    Delete -> "DELETE"
    Patch -> "PATCH"
    Head -> "HEAD"
    Options -> "OPTIONS"
    Trace -> "TRACE"
    Connect -> "CONNECT"
    Other(s) -> uppercase(s)
  }
}

/// Sanitize a string to be safe for use in filenames
///
/// Replaces characters that are problematic in filenames with underscores.
/// Allows alphanumeric, hyphens, periods, and underscores.
fn format_filename(input: String) -> String {
  input
  |> to_graphemes()
  |> list.map(format_filename_character)
  |> join("")
}

/// Truncate a string to a maximum length
fn trim_string(input: String, max_length: Int) -> String {
  case length(input) > max_length {
    True -> slice(input, 0, max_length)
    False -> input
  }
}

/// Generate a hash from a string
fn create_hash(input: String) -> String {
  let bits = from_string(input)
  let hash_bits = hash(Sha256, bits)
  base16_encode(hash_bits)
  |> lowercase()
}

@external(erlang, "dream_http_client_fs_shim", "atomic_write")
fn save_atomically(file_path: String, content: String) -> Result(Nil, String)

fn get_recording(file: #(String, Recording)) -> Recording {
  file.1
}

fn load_files(
  files: List(String),
  directory: String,
) -> Result(List(#(String, Recording)), StorageError) {
  files |> filter(ends_with(_, ".json")) |> try_map(load_file(_, directory))
}

fn load_file(
  filename: String,
  directory: String,
) -> Result(#(String, Recording), StorageError) {
  let path = directory <> "/" <> filename
  use content <- try(read(path) |> map_error(FileReadFailed(path, _)))
  use file <- try(
    parse_recording_file(content) |> map_error(RecordingDecodeFailed(path, _)),
  )
  case first(file.entries) {
    Ok(entry) -> Ok(#(path, entry))
    Error(Nil) -> Error(EmptyRecording(path))
  }
}

fn save_entry(
  rec: Recording,
  directory: String,
  key: MatchKey,
) -> Result(Nil, StorageError) {
  save_recording_immediately(directory, rec, key(rec.request))
}

fn format_filename_character(char: String) -> String {
  case char {
    "a"
    | "b"
    | "c"
    | "d"
    | "e"
    | "f"
    | "g"
    | "h"
    | "i"
    | "j"
    | "k"
    | "l"
    | "m"
    | "n"
    | "o"
    | "p"
    | "q"
    | "r"
    | "s"
    | "t"
    | "u"
    | "v"
    | "w"
    | "x"
    | "y"
    | "z" -> char
    "A"
    | "B"
    | "C"
    | "D"
    | "E"
    | "F"
    | "G"
    | "H"
    | "I"
    | "J"
    | "K"
    | "L"
    | "M"
    | "N"
    | "O"
    | "P"
    | "Q"
    | "R"
    | "S"
    | "T"
    | "U"
    | "V"
    | "W"
    | "X"
    | "Y"
    | "Z" -> char
    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" -> char
    "-" | "." | "_" -> char
    _ -> "_"
  }
}
