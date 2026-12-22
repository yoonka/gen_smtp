%% A message ends at <CRLF>.<CRLF> however the client's bytes are split into
%% reads, and at once. The first CRLF can be the one that ended the DATA
%% command: a message with no data (RFC 5321 section 4.1.1.4).
-module(gen_smtp_server_session_end_of_data_test).

-include_lib("eunit/include/eunit.hrl").

-define(PORT, 9883).
-define(MESSAGE, <<"Subject: x\r\n\r\nbody">>).

end_of_data_test_() ->
    {foreach, local, fun setup/0, fun cleanup/1, [
        fun(Sock) ->
            {"A dot line right after the 354 ends a message with no data", fun() ->
                start_data(Sock),
                ?assertEqual(<<"250 queued\r\n">>, cmd(Sock, ".")),
                ?assertEqual(<<>>, data()),
                ?assertEqual(<<"250 Ok\r\n">>, cmd(Sock, "NOOP"))
            end}
        end,
        fun(Sock) ->
            {"An end-of-data line split across two reads ends the message at once", fun() ->
                start_data(Sock),
                sends(Sock, [[?MESSAGE, "\r\n."], "\r\n"]),
                %% Not after a quiet second.
                ?assertEqual(<<"250 queued\r\n">>, reply(Sock, 500)),
                ?assertEqual(?MESSAGE, data())
            end}
        end,
        fun(Sock) ->
            {"An end-of-data line split across three reads ends the message", fun() ->
                start_data(Sock),
                sends(Sock, [[?MESSAGE, "\r\n"], ".", "\r\n"]),
                ?assertEqual(<<"250 queued\r\n">>, reply(Sock, 500)),
                ?assertEqual(?MESSAGE, data())
            end}
        end,
        fun(Sock) ->
            {"An end-of-data line sent a byte at a time ends the message", fun() ->
                start_data(Sock),
                sends(Sock, [?MESSAGE, "\r", "\n", ".", "\r", "\n"]),
                ?assertEqual(<<"250 queued\r\n">>, reply(Sock, 500)),
                ?assertEqual(?MESSAGE, data())
            end}
        end,
        fun(Sock) ->
            {"A command sent right behind a split end-of-data line is answered", fun() ->
                start_data(Sock),
                sends(Sock, [[?MESSAGE, "\r\n."], "\r\n", "QUIT\r\n"]),
                ?assertEqual(<<"250 queued\r\n">>, reply(Sock, 500)),
                ?assertEqual(<<"221 Bye\r\n">>, reply(Sock, 500)),
                ?assertEqual(?MESSAGE, data())
            end}
        end,
        fun(Sock) ->
            {"A command in the read that completes the end-of-data line is answered", fun() ->
                start_data(Sock),
                sends(Sock, [[?MESSAGE, "\r"], "\n.\r\nNOOP\r\n"]),
                ?assertEqual(<<"250 queued\r\n">>, reply(Sock, 500)),
                ?assertEqual(<<"250 Ok\r\n">>, reply(Sock, 500)),
                %% The CR that came with the message is the line's, not the
                %% message's.
                ?assertEqual(?MESSAGE, data())
            end}
        end,
        fun(Sock) ->
            {"A dot-stuffed line split across two reads does not end the message", fun() ->
                start_data(Sock),
                sends(Sock, [[?MESSAGE, "\r\n."], ".\r\nmore"]),
                ?assertEqual({error, timeout}, gen_tcp:recv(Sock, 0, 300)),
                ?assertEqual(<<"250 queued\r\n">>, cmd(Sock, "\r\n.")),
                ?assertEqual(<<?MESSAGE/binary, "\r\n.\r\nmore">>, data())
            end}
        end,
        fun(Sock) ->
            {"A message with no data behind a pipelined DATA", fun() ->
                start_data(Sock),
                ok = gen_tcp:send(Sock, [
                    [?MESSAGE, "\r\n.\r\n"],
                    "MAIL FROM:<second@example.com>\r\n",
                    "RCPT TO:<rcpt@example.com>\r\n",
                    "DATA\r\n",
                    ".\r\n",
                    "NOOP\r\n"
                ]),
                ?assertMatch(
                    [
                        <<"250 queued\r\n">>,
                        <<"250 ", _/binary>>,
                        <<"250 ", _/binary>>,
                        <<"354 ", _/binary>>,
                        <<"250 queued\r\n">>,
                        <<"250 Ok\r\n">>
                    ],
                    [reply(Sock) || _ <- lists:seq(1, 6)]
                ),
                ?assertEqual(?MESSAGE, data()),
                ?assertEqual(<<>>, data())
            end}
        end
    ]}.

%% allow_bare_newlines is false, the default: no CRLF of these messages, however
%% it is split, is a bare newline.
setup() ->
    flush(),
    {ok, _} = application:ensure_all_started(gen_smtp),
    {ok, _} = gen_smtp_server:start(
        smtp_server_capture,
        [
            {sessionoptions, [{callbackoptions, [{capture, self()}]}]},
            {domain, "localhost"},
            {port, ?PORT}
        ]
    ),
    {ok, Sock} = gen_tcp:connect("localhost", ?PORT, [binary, {active, false}, {packet, line}, {nodelay, true}]),
    ?assertMatch(<<"220 ", _/binary>>, reply(Sock)),
    ?assertMatch(<<"250", _/binary>>, cmd(Sock, "EHLO client.example.com")),
    Sock.

cleanup(Sock) ->
    gen_tcp:close(Sock),
    gen_smtp_server:stop(gen_smtp_server).

%% Opens a transaction, up to the 354.
start_data(Sock) ->
    ?assertMatch(<<"250 ", _/binary>>, cmd(Sock, "MAIL FROM:<sender@example.com>")),
    ?assertMatch(<<"250 ", _/binary>>, cmd(Sock, "RCPT TO:<rcpt@example.com>")),
    ?assertMatch(<<"354 ", _/binary>>, cmd(Sock, "DATA")).

%% Sends each part in a segment of its own, so that the session reads it on
%% its own.
sends(Sock, Parts) ->
    lists:foreach(
        fun(Part) ->
            ok = gen_tcp:send(Sock, Part),
            timer:sleep(100)
        end,
        Parts
    ).

%% The message the callback module received.
data() ->
    receive
        {data, Data} -> Data
    after 1000 -> error(no_message)
    end.

%% Drops the messages an earlier test left behind.
flush() ->
    receive
        {data, _} -> flush()
    after 0 -> ok
    end.

%% Sends a line and returns the reply to it.
cmd(Sock, Line) ->
    ok = gen_tcp:send(Sock, [Line, "\r\n"]),
    reply(Sock).

%% Reads one reply, joining the lines of a multi-line one.
reply(Sock) ->
    reply(Sock, 2000).

reply(Sock, Timeout) ->
    reply(Sock, Timeout, <<>>).

reply(Sock, Timeout, Acc) ->
    {ok, Line} = gen_tcp:recv(Sock, 0, Timeout),
    case Line of
        <<_:3/binary, "-", _/binary>> -> reply(Sock, Timeout, <<Acc/binary, Line/binary>>);
        _ -> <<Acc/binary, Line/binary>>
    end.
