-module(http_gun_h2_server).

-export([start/0, held/0, await_held/0, release/1]).

start() -> start(none).

%% Each connection reads the client preface, tells the caller
%% {settings_held, Pid}, and sends its initial SETTINGS only after `release`.
held() -> start(self()).

await_held() ->
    receive {settings_held, P} -> P after 2000 -> error(no_connection) end.

release(P) ->
    P ! release,
    nil.

%% Holder is told about each connection held before SETTINGS, or `none`.
start(Holder) ->
    application:ensure_all_started(ssl),
    {ok, L} = ssl:listen(0,
                         [binary,
                          {active, false},
                          {reuseaddr, true},
                          {ip, {127, 0, 0, 1}},
                          {certfile, "test/fixtures/localhost.crt"},
                          {keyfile, "test/fixtures/localhost.key"},
                          {alpn_preferred_protocols, [<<"h2">>]}]),
    {ok, {_, Port}} = ssl:sockname(L),
    spawn(fun () -> accept(L, Holder) end),
    Port.

accept(L, Holder) ->
    case ssl:transport_accept(L, 5000) of
        {ok, S} ->
            case ssl:handshake(S, 5000) of
                {ok, S} ->
                    P = spawn(fun () ->
                                      receive
                                          go ->
                                              {ok, <<"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n">>} =
                                                  ssl:recv(S, 24, 5000),
                                              case Holder of
                                                  none -> ok;
                                                  _ ->
                                                      Holder ! {settings_held, self()},
                                                      receive
                                                          release -> ok
                                                      after 5000 ->
                                                          ssl:close(S),
                                                          exit(normal)
                                                      end
                                              end,
                                              ok = ssl:send(S,
                                                            cow_http2:settings(#{max_concurrent_streams
                                                                                     => 1000})),
                                              loop(S,
                                                   <<>>,
                                                   cow_hpack:init(),
                                                   cow_hpack:init(),
                                                   erlang:unique_integer([positive]))
                                      end
                              end),
                    ok = ssl:controlling_process(S, P),
                    P ! go,
                    accept(L, Holder);
                {error, _} ->
                    ssl:close(S),
                    accept(L, Holder)
            end;
        _ -> ssl:close(L)
    end.

loop(S, B, Decode, Encode, Id) -> loop(S, B, Decode, Encode, Id, #{}).

loop(S, B, Decode, Encode, Id, Pending) ->
    case cow_http2:parse(B) of
        more ->
            case ssl:recv(S, 0, 10000) of
                {ok, D} -> loop(S, <<B/binary, D/binary>>, Decode, Encode, Id, Pending);
                _ -> ssl:close(S)
            end;
        {ok, {settings, _}, Rest} ->
            ssl:send(S, cow_http2:settings_ack()),
            loop(S, Rest, Decode, Encode, Id, Pending);
        {ok, {headers, Stream, _, head_fin, Block}, Rest} ->
            {H, D1} = cow_hpack:decode(Block, Decode),
            Path = proplists:get_value(<<":path">>, H),
            ExtraHeaders = case Path of
                <<"/many-headers">> -> lists:duplicate(111, {<<"x-many">>, <<"a">>});
                _ -> []
            end,
            {HB, E1} = cow_hpack:encode([{<<":status">>, <<"200">>},
                                         {<<"x-connection">>, integer_to_binary(Id)} | ExtraHeaders],
                                        Encode),
            ssl:send(S, cow_http2:headers(Stream, nofin, HB)),
            Pending1 = case Path of
                           <<"/window-demand">> ->
                               DataBlock = binary:copy(<<42>>, 8192),
                               ok = ssl:send(S,
                                             [cow_http2:data(Stream, nofin, DataBlock),
                                              cow_http2:data(Stream, nofin, DataBlock)]),
                               Pending#{Stream => window};
                           _ ->
                               case Path of
                                   <<"/slow">> ->
                                       ssl:send(S, cow_http2:data(Stream, nofin, <<"first">>));
                                   <<"/reset">> ->
                                       ssl:send(S, cow_http2:rst_stream(Stream, cancel));
                                   <<"/capacity-zero">> ->
                                       ssl:send(S,
                                                [cow_http2:settings(#{max_concurrent_streams => 0}),
                                                 cow_http2:data(Stream, fin, <<"done">>)]);
                                   <<"/goaway-active">> ->
                                       ssl:send(S, [cow_http2:goaway(Stream, no_error, <<>>),
                                           [cow_http2:data(Id0, fin, <<"tail">>) || {Id0, slow} <- maps:to_list(Pending)],
                                           cow_http2:data(Stream, fin, <<"done">>)]);
                                   <<"/goaway-hold">> ->
                                       %% Earlier streams stay open: the connection drains.
                                       ssl:send(S,
                                                [cow_http2:goaway(Stream, no_error, <<>>),
                                                 cow_http2:data(Stream, fin, <<"done">>)]);
                                   <<"/goaway">> ->
                                       ssl:send(S,
                                                [cow_http2:goaway(Stream, no_error, <<>>),
                                                 cow_http2:data(Stream, fin, <<"done">>)]);
                                   _ -> ssl:send(S, cow_http2:data(Stream, fin, <<0, 255, 128>>))
                               end,
                               case Path of <<"/slow">> -> Pending#{Stream => slow}; _ -> Pending end
                       end,
            loop(S, Rest, D1, E1, Id, Pending1);
        {ok, {window_update, Stream, _}, Rest} when map_get(Stream, Pending) =:= window ->
            ok = ssl:send(S, cow_http2:data(Stream, fin, <<"end">>)),
            loop(S, Rest, Decode, Encode, Id, maps:remove(Stream, Pending));
        {ok, {ping, V}, Rest} ->
            ssl:send(S, cow_http2:ping_ack(V)),
            loop(S, Rest, Decode, Encode, Id, Pending);
        {ok, _, Rest} -> loop(S, Rest, Decode, Encode, Id, Pending);
        _ -> ssl:close(S)
    end.
