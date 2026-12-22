-module(pull_probe_ffi).

%% Observe the public Gun calls from one reader and its children. A private
%% trace session keeps other streams and other tests out of the result.
-export([start/0, observe/1, requests/1, stop/1]).

start() ->
    Observer = spawn_link(?MODULE, observe, [self()]),
    receive {ready, Observer} -> Observer end.

observe(Reader) ->
    {module, gun} = code:ensure_loaded(gun),
    Monitor = erlang:monitor(process, Reader),
    Session = trace:session_create(?MODULE, self(), []),
    try
        1 = trace:function(Session, {gun, request, 6}, true, [global]),
        1 = trace:function(Session, {gun, update_flow, 3}, true, [global]),
        1 = trace:process(Session, Reader, true, [call, set_on_spawn]),
        Reader ! {ready, self()},
        collect(Session, Monitor, [], none)
    after
        trace:session_destroy(Session)
    end.

%% Wait for delivery of the trace messages preceding each snapshot. This
%% observes the boundary at each pull without a sleep or a polling loop.
collect(Session, Monitor, Calls, Snapshot) ->
    receive
        {trace, _, call, {gun, request, [_, _, _, _, _, Options]}} ->
            collect(Session, Monitor, [maps:get(flow, Options) | Calls], Snapshot);
        {trace, _, call, {gun, update_flow, [_, _, Amount]}} ->
            collect(Session, Monitor, [Amount | Calls], Snapshot);
        {snapshot, From} ->
            collect(Session, Monitor, Calls, {From, trace:delivered(Session, all)});
        {trace_delivered, all, Ref} ->
            {From, Ref} = Snapshot,
            From ! {requests, self(), lists:reverse(Calls)},
            collect(Session, Monitor, [], none);
        {'DOWN', Monitor, process, _Reader, _Reason} -> ok;
        stop -> ok
    end.

requests(Observer) ->
    Observer ! {snapshot, self()},
    receive {requests, Observer, Calls} -> Calls end.

stop(Observer) ->
    Monitor = erlang:monitor(process, Observer),
    Observer ! stop,
    receive {'DOWN', Monitor, process, Observer, normal} -> nil end.
