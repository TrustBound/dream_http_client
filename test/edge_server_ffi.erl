-module(edge_server_ffi).

%% A small HTTP server for the tests. It sends the exact bytes of server
%% edge cases that the mock server cannot produce: trailers, stalled
%% bodies, empty bodies, chunks 100 ms apart, closed connections, redirect
%% loops and HTTP/2 frames such as RST_STREAM and GOAWAY. The `echo_body`
%% scenario sends the body of the request back, and `echo_head` sends its
%% head back.
%%
%% start/1 returns {Port, Listener}. stop/1 stops the listener and every
%% connection process, which are linked to it.
%%
%% The `h2s_` scenarios serve many HTTP/2 streams on each connection, so the
%% tests can check how the pool shares a connection. Each connection knows
%% its number: 1 for the first connection to the listener.
%%
%% requests_received/1 returns the number of HTTP/1.1 requests, and of
%% `h2_` HTTP/2 requests, that the server on a port read.

-export([listen_tcp/2, listen_tls/4, handle_tls/3, handle_tcp/3]).
-export([start/1, start_tls/3, stop/1, kill_connections/1, stop_connections/1, flood_sent/1,
         requests_received/1, await_request/0, await_settings/0, send_settings/1,
         await_cancel/0, suspend_connections/1, lose_connections/1]).

start(Scenario) ->
    Parent = self(),
    Listener = spawn(?MODULE, listen_tcp, [Parent, observe(Scenario, Parent)]),
    receive
        {edge_server_port, Listener, Port} -> {Port, Listener}
    end.

%% Hold the first response open until the reader or its idle timer
%% cancels it. Report the wire event before the reader asks for more.
observe(<<"pending_settings">>, Parent) -> {pending_settings, Parent};
observe(<<"waiting_http">>, Parent) -> {waiting_http, Parent};
observe(<<"waiting_h2">>, Parent) -> {waiting_h2, Parent};
observe(<<"paused_http">>, Parent) -> {paused_http, Parent};
observe(<<"paused_h2">>, Parent) -> {paused_h2, Parent};
observe(Scenario, _Parent) -> Scenario.

await_settings() ->
    receive {waiting_settings, Peer} -> Peer end.

send_settings(Peer) ->
    Peer ! send_settings,
    nil.

await_request() ->
    receive request_received -> nil end.

await_cancel() ->
    receive {pull_cancelled, Event} -> Event end.

%% Starts a TLS listener for an `h2s_` scenario. It offers only h2 with ALPN,
%% so the client must negotiate HTTP/2 the way it does with a real server.
start_tls(Scenario, CertFile, KeyFile) ->
    Parent = self(),
    Listener = spawn(?MODULE, listen_tls, [Parent, Scenario, CertFile, KeyFile]),
    receive
        {edge_server_port, Listener, Port} -> {Port, Listener}
    end.

tls_accept_loop(Socket, Scenario, Number) ->
    {ok, Transport} = ssl:transport_accept(Socket),
    Handler = spawn_link(?MODULE, handle_tls, [Scenario, Transport, Number]),
    ok = ssl:controlling_process(Transport, Handler),
    Handler ! go,
    tls_accept_loop(Socket, Scenario, Number + 1).

stop({_Port, Listener}) ->
    MonitorRef = erlang:monitor(process, Listener),
    exit(Listener, kill),
    receive
        {'DOWN', MonitorRef, process, Listener, _Reason} -> nil
    end.

%% Waits until the client has a connection to the port, gives the request
%% time to reach the server, then kills the connection processes. A
%% request on them sees its connection process stop.
kill_connections(Port) ->
    end_connections(Port, kill).

%% As kill_connections/1, but the connection processes stop with the reason
%% `shutdown`, as a connection does that lost its socket.
stop_connections(Port) ->
    end_connections(Port, shutdown).

%% Suspends the connection processes to the port, so a request sent to them
%% waits in their mailbox. Returns the number of suspended connections.
suspend_connections(Port) ->
    Pids = connections(Port),
    lists:foreach(fun sys:suspend/1, Pids),
    length(Pids).

%% As stop_connections/1, but the connection processes stop with the reason
%% {shutdown, closed}, as gun stops by itself after it lost its socket.
lose_connections(Port) ->
    end_connections(Port, {shutdown, closed}).

connections(Port) ->
    [Pid || {{_Scheme, _Host, P, _Protocols, _Authority, _Pool}, Pid, _, _, _}
                <- ets:tab2list(dream_http_client_connections), P =:= Port].

end_connections(Port, Reason) ->
    case [Pid || {{_Scheme, _Host, P, _Protocols, _Authority, _Pool}, Pid, _, _, _}
                     <- ets:tab2list(dream_http_client_connections), P =:= Port] of
        [] ->
            timer:sleep(10),
            end_connections(Port, Reason);
        Pids ->
            timer:sleep(100),
            [exit(Pid, Reason) || Pid <- Pids],
            length(Pids)
    end.

accept_loop(Socket, Scenario, Number) ->
    {ok, Client} = gen_tcp:accept(Socket),
    Handler = spawn_link(?MODULE, handle_tcp, [Scenario, Client, Number]),
    ok = gen_tcp:controlling_process(Client, Handler),
    Handler ! go,
    accept_loop(Socket, Scenario, Number + 1).

serve({pending_settings, _Parent} = Scenario, Socket, Number) ->
    serve_h2_streams(Scenario, {gen_tcp, Socket}, Number);
serve({waiting_http, Parent}, Socket, 1) ->
    ok = read_request(Socket, <<>>),
    Parent ! request_received,
    {error, closed} = gen_tcp:recv(Socket, 0),
    Parent ! {pull_cancelled, <<"closed">>};
serve({waiting_http, Parent}, Socket, 2) ->
    serve({paused_http, Parent}, Socket, 2);
serve({waiting_h2, _Parent} = Scenario, Socket, Number) ->
    serve_h2_streams(Scenario, {gen_tcp, Socket}, Number);
serve({paused_http, Parent}, Socket, 1) ->
    ok = read_request(Socket, <<>>),
    send(Socket, <<"HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n3\r\none\r\n">>),
    {error, closed} = gen_tcp:recv(Socket, 0),
    Parent ! {pull_cancelled, <<"closed">>};
serve({paused_http, _Parent}, Socket, 2) ->
    ok = read_request(Socket, <<>>),
    send(Socket, <<"HTTP/1.1 200 OK\r\ncontent-length: 3\r\n\r\nnew">>);
serve({paused_h2, _Parent} = Scenario, Socket, Number) ->
    serve_h2_streams(Scenario, {gen_tcp, Socket}, Number);
serve(<<"h2s_", _/binary>> = Scenario, Socket, Number) ->
    serve_h2_streams(Scenario, {gen_tcp, Socket}, Number);
serve(<<"echo_body">>, Socket, _Number) ->
    serve_echo(Socket);
serve(<<"echo_head">>, Socket, _Number) ->
    serve_echo_head(Socket);
serve(Scenario, Socket, _Number) ->
    serve(Scenario, Socket).

%% Reads one request that has a content-length, and sends its body back
%% with the same bytes.
serve_echo(Socket) ->
    {Head, Rest} = read_head(Socket, <<>>),
    [_, LengthAndMore] = binary:split(Head, <<"content-length: ">>),
    [LengthText | _] = binary:split(LengthAndMore, <<"\r\n">>),
    Length = binary_to_integer(LengthText),
    Body = read_body(Socket, Rest, Length),
    send(Socket, [<<"HTTP/1.1 200 OK\r\ncontent-length: ">>, LengthText, <<"\r\n\r\n">>, Body]),
    hold(Socket).

%% Reads one request head and sends it back as the body, with a header
%% whose name has capital letters.
serve_echo_head(Socket) ->
    {Head, _Rest} = read_head(Socket, <<>>),
    send(Socket, [<<"HTTP/1.1 200 OK\r\nX-Request-Id: req-42\r\ncontent-length: ">>,
                  integer_to_binary(byte_size(Head)), <<"\r\n\r\n">>, Head]),
    hold(Socket).

read_head(Socket, Buffer) ->
    case binary:split(Buffer, <<"\r\n\r\n">>) of
        [Head, Rest] ->
            {<<Head/binary, "\r\n">>, Rest};
        [_] ->
            {ok, Data} = gen_tcp:recv(Socket, 0),
            read_head(Socket, <<Buffer/binary, Data/binary>>)
    end.

read_body(_Socket, Buffer, Length) when byte_size(Buffer) >= Length ->
    Buffer;
read_body(Socket, Buffer, Length) ->
    {ok, Data} = gen_tcp:recv(Socket, 0),
    read_body(Socket, <<Buffer/binary, Data/binary>>, Length).

%% ============================================================================
%% HTTP/1.1 scenarios
%% ============================================================================

serve(<<"h2_", _/binary>> = Scenario, Socket) ->
    serve_h2(Scenario, Socket);
serve(Scenario, Socket) ->
    case read_request(Socket, <<>>) of
        ok ->
            count_request(Socket),
            respond(Scenario, Socket),
            %% A keep-alive connection can carry more requests.
            serve(Scenario, Socket);
        closed ->
            ok
    end.

read_request(Socket, Buffer) ->
    case binary:match(Buffer, <<"\r\n\r\n">>) of
        {_Pos, _Len} ->
            ok;
        nomatch ->
            case gen_tcp:recv(Socket, 0) of
                {ok, Data} -> read_request(Socket, <<Buffer/binary, Data/binary>>);
                {error, _Reason} -> closed
            end
    end.

%% Adds one to the request count of the server that Socket belongs to.
count_request(Socket) ->
    {ok, Port} = inet:port(Socket),
    counters:add(persistent_term:get({edge_server_requests, Port}), 1, 1).

%% The number of HTTP/1.1 and `h2_` HTTP/2 requests that the server on Port read.
requests_received(Port) ->
    counters:get(persistent_term:get({edge_server_requests, Port}), 1).

%% Waits until the client closes the connection.
hold(Socket) ->
    _ = gen_tcp:recv(Socket, 0),
    exit(normal).

respond(<<"silent">>, Socket) ->
    hold(Socket);
respond(<<"close">>, Socket) ->
    gen_tcp:close(Socket),
    exit(normal);
respond(<<"reset">>, Socket) ->
    ok = inet:setopts(Socket, [{linger, {true, 0}}]),
    gen_tcp:close(Socket),
    exit(normal);
respond(<<"redirect_loop">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 302 Found\r\n">>,
                  <<"location: /loop\r\n">>,
                  <<"content-length: 0\r\n\r\n">>]);
respond(<<"bad_location">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 302 Found\r\n">>,
                  <<"location: http://bad host/\r\n">>,
                  <<"content-length: 0\r\n\r\n">>]);
respond(<<"trailers">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"transfer-encoding: chunked\r\n">>,
                  <<"trailer: x-checksum\r\n\r\n">>,
                  <<"5\r\nhello\r\n">>,
                  <<"0\r\nx-checksum: abc\r\n\r\n">>]);
respond(<<"chunks">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"transfer-encoding: chunked\r\n\r\n">>,
                  <<"3\r\none\r\n">>]),
    timer:sleep(100),
    send(Socket, <<"3\r\ntwo\r\n">>),
    timer:sleep(100),
    send(Socket, <<"5\r\nthree\r\n0\r\n\r\n">>);
respond(<<"created_stream">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 201 Created\r\n">>,
                  <<"transfer-encoding: chunked\r\n\r\n">>,
                  <<"3\r\none\r\n0\r\n\r\n">>]);
respond(<<"chunk_then_close">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"transfer-encoding: chunked\r\n\r\n">>,
                  <<"3\r\none\r\n">>]),
    timer:sleep(100),
    gen_tcp:close(Socket),
    exit(normal);
respond(<<"flood">>, Socket) ->
    %% 64 MB, which is more than the socket buffers hold. The server can
    %% send all of it only when the client keeps reading.
    {ok, Port} = inet:port(Socket),
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"content-length: 67108864\r\n\r\n">>]),
    flood(Socket, binary:copy(<<0>>, 65536), 1024),
    persistent_term:put({edge_server_flood_sent, Port}, true);
respond(<<"sixteen_parts">>, Socket) ->
    %% 16 body parts, 20 ms apart, so the client reads 16 data messages. The
    %% last one ends the response.
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"content-length: 16\r\n\r\n">>]),
    send_parts(Socket, 16);
respond(<<"hints_then_error">>, Socket) ->
    send(Socket, <<"HTTP/1.1 103 Early Hints\r\n\r\n">>),
    respond(<<"error_parts">>, Socket);
respond(<<"error_parts">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 500 Internal Server Error\r\n">>,
                  <<"transfer-encoding: chunked\r\n">>,
                  <<"trailer: x-checksum\r\n\r\n">>,
                  <<"5\r\nhello\r\n">>]),
    timer:sleep(50),
    send(Socket, <<"5\r\nworld\r\n">>),
    timer:sleep(50),
    send(Socket, <<"0\r\nx-checksum: abc\r\n\r\n">>);
respond(<<"close_after_response">>, Socket) ->
    %% A complete response, then the server closes the connection and does
    %% not say so in a header.
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"content-length: 2\r\n\r\n">>,
                  <<"ok">>]),
    gen_tcp:close(Socket),
    exit(normal);
respond(<<"early_hints">>, Socket) ->
    %% Two 1xx responses, then the final response.
    send(Socket, [<<"HTTP/1.1 103 Early Hints\r\n">>,
                  <<"link: </style.css>; rel=preload\r\n\r\n">>,
                  <<"HTTP/1.1 103 Early Hints\r\n">>,
                  <<"link: </app.js>; rel=preload\r\n\r\n">>,
                  <<"HTTP/1.1 200 OK\r\n">>,
                  <<"content-length: 2\r\n\r\n">>,
                  <<"ok">>]);
respond(<<"set_cookie">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"set-cookie: session=abc123\r\n">>,
                  <<"content-length: 2\r\n\r\n">>,
                  <<"ok">>]);
respond(<<"no_content">>, Socket) ->
    send(Socket, <<"HTTP/1.1 204 No Content\r\n\r\n">>);
respond(<<"empty">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"content-length: 0\r\n\r\n">>]);
respond(<<"content_range">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 206 Partial Content\r\n">>,
                  <<"content-range: bytes 0-3/10\r\n">>,
                  <<"content-length: 4\r\n\r\n">>,
                  <<"part">>]);
respond(<<"stall_body">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 200 OK\r\n">>,
                  <<"content-length: 10\r\n\r\n">>]),
    hold(Socket);
respond(<<"server_error">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 500 Internal Server Error\r\n">>,
                  <<"content-length: 4\r\n\r\n">>,
                  <<"oops">>]);
respond(<<"error_stall">>, Socket) ->
    send(Socket, [<<"HTTP/1.1 500 Internal Server Error\r\n">>,
                  <<"content-length: 10\r\n\r\n">>]),
    hold(Socket).

send(Socket, Data) ->
    ok = gen_tcp:send(Socket, Data).

%% Sends Block to the client Count times. Stops when the client closed the
%% connection.
flood(_Socket, _Block, 0) ->
    ok;
flood(Socket, Block, Count) ->
    case gen_tcp:send(Socket, Block) of
        ok -> flood(Socket, Block, Count - 1);
        {error, _Reason} -> exit(normal)
    end.

%% True when the `flood` server on Port sent its whole body.
flood_sent(Port) ->
    persistent_term:get({edge_server_flood_sent, Port}, false).

%% ============================================================================
%% HTTP/2 scenarios (prior knowledge, over TCP)
%% ============================================================================

serve_h2(Scenario, Socket) ->
    {ok, <<"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n">>} = gen_tcp:recv(Socket, 24),
    send(Socket, [cow_http2:settings(#{}), cow_http2:settings_ack()]),
    StreamId = await_headers(Socket, <<>>),
    count_request(Socket),
    respond_h2(Scenario, Socket, StreamId),
    hold(Socket).

%% Reads frames until the client sends the HEADERS frame of a request.
await_headers(Socket, Buffer) ->
    case cow_http2:parse(Buffer) of
        {ok, {headers, StreamId, _IsFin, _HeadFin, _HeaderBlock}, _Rest} ->
            StreamId;
        {ok, _Frame, Rest} ->
            await_headers(Socket, Rest);
        {ignore, Rest} ->
            await_headers(Socket, Rest);
        more ->
            {ok, Data} = gen_tcp:recv(Socket, 0),
            await_headers(Socket, <<Buffer/binary, Data/binary>>)
    end.

respond_h2(<<"h2_rst">>, Socket, StreamId) ->
    send(Socket, cow_http2:rst_stream(StreamId, internal_error));
respond_h2(<<"h2_rst_http11">>, Socket, StreamId) ->
    send(Socket, cow_http2:rst_stream(StreamId, http_1_1_required));
respond_h2(<<"h2_rst_unknown">>, Socket, StreamId) ->
    %% A RST_STREAM frame with the error code 255, which RFC 9113 does not
    %% define.
    send(Socket, <<4:24, 3:8, 0:8, 0:1, StreamId:31, 255:32>>);
respond_h2(<<"h2_rst_after_headers">>, Socket, StreamId) ->
    send(Socket, [ok_headers(StreamId), cow_http2:rst_stream(StreamId, internal_error)]);
respond_h2(<<"h2_close">>, Socket, _StreamId) ->
    %% Reads the request and closes the connection with no answer.
    gen_tcp:close(Socket);
respond_h2(<<"h2_goaway">>, Socket, _StreamId) ->
    send(Socket, cow_http2:goaway(0, no_error, <<>>));
respond_h2(<<"h2_error_before_headers">>, Socket, _StreamId) ->
    send(Socket, cow_http2:data(0, fin, <<>>));
respond_h2(<<"h2_connection_error">>, Socket, StreamId) ->
    %% A DATA frame on stream 0 is a connection error (RFC 7540 6.1).
    send(Socket, [ok_headers(StreamId), cow_http2:data(0, fin, <<>>)]).

ok_headers(StreamId) ->
    {HeaderBlock, _State} = cow_hpack:encode([{<<":status">>, <<"200">>}]),
    cow_http2:headers(StreamId, nofin, HeaderBlock).

%% ============================================================================
%% HTTP/2 scenarios with many streams on one connection
%% ============================================================================

%% h2s_limit_2: the server allows 2 streams at a time. Each stream gets
%% response headers and stays open.
%% h2s_limit_raise: the server allows 1 stream, and raises the limit to 10
%% after the first stream. Each stream gets headers and stays open.
%% h2s_refuse_first: connection 1 refuses its first stream with
%% REFUSED_STREAM. Every other stream gets a complete 200 response.
%% h2s_goaway_second: on connection 1, stream 1 gets headers and stays open,
%% and stream 3 gets a GOAWAY that keeps stream 1. Every stream on another
%% connection gets a complete 200 response.
%% h2s_sixteen_parts: each stream gets 16 DATA frames, 20 ms apart.
%% h2s_early_hints: each stream gets a 103 response, then a complete 200.
%% h2s_no_settings: the server never sends its SETTINGS frame.
serve_h2_streams(<<"h2s_no_settings">>, Socket, _Number) ->
    {ok, <<"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n">>} = recv(Socket, 24),
    _ = recv(Socket, 0),
    exit(normal);
serve_h2_streams(Scenario, Socket, Number) ->
    {ok, <<"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n">>} = recv(Socket, 24),
    case Scenario of
        {pending_settings, Parent} ->
            Parent ! {waiting_settings, self()},
            receive send_settings -> ok end;
        _ -> ok
    end,
    send_to(Socket, [cow_http2:settings(initial_settings(Scenario)), cow_http2:settings_ack()]),
    stream_loop(Scenario, Socket, Number, <<>>).

initial_settings(<<"h2s_limit_2">>) -> #{max_concurrent_streams => 2};
initial_settings(<<"h2s_limit_raise">>) -> #{max_concurrent_streams => 1};
initial_settings(_Scenario) -> #{}.

stream_loop(Scenario, Socket, Number, Buffer) ->
    case next_request_event(Socket, Buffer) of
        {cancel, StreamId, Rest} ->
            observe_reset(Scenario, Number, StreamId),
            stream_loop(Scenario, Socket, Number, Rest);
        {ok, StreamId, Rest} ->
            respond_stream(Scenario, Socket, Number, StreamId),
            stream_loop(Scenario, Socket, Number, Rest);
        closed ->
            exit(normal)
    end.

observe_reset({waiting_h2, Parent}, 1, 1) ->
    Parent ! {pull_cancelled, <<"cancel">>};
observe_reset({paused_h2, Parent}, 1, 1) ->
    Parent ! {pull_cancelled, <<"cancel">>};
observe_reset(_Scenario, _Number, _StreamId) ->
    ok.

%% Reads request headers or a stream cancellation with the remaining bytes.
next_request_event(Socket, Buffer) ->
    case cow_http2:parse(Buffer) of
        {ok, {headers, StreamId, _IsFin, _HeadFin, _HeaderBlock}, Rest} ->
            {ok, StreamId, Rest};
        {ok, {rst_stream, StreamId, cancel}, Rest} ->
            {cancel, StreamId, Rest};
        {ok, _Frame, Rest} ->
            next_request_event(Socket, Rest);
        {ignore, Rest} ->
            next_request_event(Socket, Rest);
        more ->
            case recv(Socket, 0) of
                {ok, Data} -> next_request_event(Socket, <<Buffer/binary, Data/binary>>);
                {error, _Reason} -> closed
            end
    end.

respond_stream({pending_settings, _Parent}, Socket, Number, StreamId) ->
    %% The first request after cancellation must still have stream ID 1.
    Identity = [integer_to_binary(Number), <<"/">>, integer_to_binary(StreamId)],
    send_to(Socket, [ok_headers(StreamId), cow_http2:data(StreamId, fin, Identity)]);
respond_stream({waiting_h2, Parent}, _Socket, 1, 1) ->
    Parent ! request_received;
respond_stream({waiting_h2, Parent}, Socket, 1, 3) ->
    respond_stream({paused_h2, Parent}, Socket, 1, 3);
respond_stream({paused_h2, _Parent}, Socket, 1, 1) ->
    %% Two frames in one write exercise data already in flight.
    send_to(Socket, [ok_headers(1), cow_http2:data(1, nofin, <<"one">>),
                     cow_http2:data(1, nofin, <<"two">>)]);
respond_stream({paused_h2, _Parent}, Socket, 1, 3) ->
    send_to(Socket, [ok_headers(3), cow_http2:data(3, fin, <<"same">>)]);
respond_stream(<<"h2s_limit_raise">>, Socket, _Number, 1) ->
    send_to(Socket, [ok_headers(1), cow_http2:settings(#{max_concurrent_streams => 10})]);
respond_stream(<<"h2s_refuse_first">>, Socket, 1, 1) ->
    send_to(Socket, cow_http2:rst_stream(1, refused_stream));
respond_stream(<<"h2s_goaway_second">>, Socket, 1, 3) ->
    send_to(Socket, cow_http2:goaway(1, no_error, <<>>));
respond_stream(<<"h2s_goaway_second">>, Socket, 1, StreamId) ->
    send_to(Socket, ok_headers(StreamId));
respond_stream(Scenario, Socket, _Number, StreamId)
        when Scenario =:= <<"h2s_refuse_first">>; Scenario =:= <<"h2s_goaway_second">> ->
    send_to(Socket, [ok_headers(StreamId), cow_http2:data(StreamId, fin, <<"ok">>)]);
respond_stream(<<"h2s_sixteen_parts">>, Socket, _Number, StreamId) ->
    %% 16 DATA frames, 20 ms apart. The last one ends the stream.
    send_to(Socket, ok_headers(StreamId)),
    send_frames(Socket, StreamId, 15),
    timer:sleep(20),
    send_to(Socket, cow_http2:data(StreamId, fin, <<"x">>));
respond_stream(<<"h2s_early_hints">>, Socket, _Number, StreamId) ->
    {Hints, _State} = cow_hpack:encode([{<<":status">>, <<"103">>}]),
    send_to(Socket, [cow_http2:headers(StreamId, nofin, Hints),
                     ok_headers(StreamId),
                     cow_http2:data(StreamId, fin, <<"ok">>)]);
respond_stream(_Scenario, Socket, _Number, StreamId) ->
    send_to(Socket, ok_headers(StreamId)).

%% Socket is {gen_tcp, Socket} or {ssl, Socket}.
recv({Module, Socket}, Length) -> Module:recv(Socket, Length).

send_to({Module, Socket}, Data) -> ok = Module:send(Socket, Data).

listen_tcp(Parent, Scenario) ->
    {ok, Socket} = gen_tcp:listen(0, [binary, {active, false}, {reuseaddr, true},
                                      {ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(Socket),
    persistent_term:put({edge_server_requests, Port}, counters:new(1, [])),
    Parent ! {edge_server_port, self(), Port},
    accept_loop(Socket, Scenario, 1).

listen_tls(Parent, Scenario, CertFile, KeyFile) ->
    {ok, Socket} = ssl:listen(0, [binary, {active, false}, {reuseaddr, true},
                                  {ip, {127, 0, 0, 1}},
                                  {certfile, binary_to_list(CertFile)},
                                  {keyfile, binary_to_list(KeyFile)},
                                  {alpn_preferred_protocols, [<<"h2">>]}]),
    {ok, {_Address, Port}} = ssl:sockname(Socket),
    Parent ! {edge_server_port, self(), Port},
    tls_accept_loop(Socket, Scenario, 1).

handle_tls(Scenario, Transport, Number) ->
    receive go -> ok end,
    {ok, Client} = ssl:handshake(Transport),
    {ok, <<"h2">>} = ssl:negotiated_protocol(Client),
    serve_h2_streams(Scenario, {ssl, Client}, Number).

handle_tcp(Scenario, Client, Number) ->
    receive go -> ok end,
    serve(Scenario, Client, Number).

send_parts(_Socket, 0) -> ok;
send_parts(Socket, N) ->
    timer:sleep(20),
    send(Socket, <<"x">>),
    send_parts(Socket, N - 1).

send_frames(_Socket, _StreamId, 0) -> ok;
send_frames(Socket, StreamId, N) ->
    timer:sleep(20),
    send_to(Socket, cow_http2:data(StreamId, nofin, <<"x">>)),
    send_frames(Socket, StreamId, N - 1).
