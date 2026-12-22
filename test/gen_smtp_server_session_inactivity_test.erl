%% The inactivity timeout counts the time a client is silent. While a message
%% is read, the reader process watches for that: the session process gets no
%% message then, so its own timeout would count the time the message takes.
%%
%% The timeout is 180 s, so these tests send the session what it would get:
%% its own timeout, and the reader's report of a silent client.
-module(gen_smtp_server_session_inactivity_test).

-include_lib("eunit/include/eunit.hrl").

-define(PORT, 9884).

inactivity_test_() ->
    {foreach, local, fun setup/0, fun cleanup/1, [
        fun(Sock) ->
            {"The session's own timeout does not end a message that is being read", fun() ->
                start_data(Sock),
                ok = gen_tcp:send(Sock, "Subject: x\r\n\r\nbody\r\n"),
                timer:sleep(100),
                session() ! timeout,
                ?assertEqual({error, timeout}, gen_tcp:recv(Sock, 0, 300)),
                ?assertEqual(<<"250 queued\r\n">>, cmd(Sock, ".")),
                ?assertEqual(<<"Subject: x\r\n\r\nbody">>, data())
            end}
        end,
        fun(Sock) ->
            {"A client reported silent while its message is read gets 421", fun() ->
                start_data(Sock),
                ok = gen_tcp:send(Sock, "Subject: x\r\n\r\nbody\r\n"),
                timer:sleep(100),
                session() ! {receive_data, {error, timeout}},
                ?assertEqual(<<"421 Error: timeout exceeded\r\n">>, reply(Sock)),
                ?assertEqual({error, closed}, gen_tcp:recv(Sock, 0, 2000))
            end}
        end,
        fun(Sock) ->
            {"Between commands, the session's own timeout ends the session", fun() ->
                ?assertEqual(<<"250 Ok\r\n">>, cmd(Sock, "NOOP")),
                session() ! timeout,
                ?assertEqual(<<"421 Error: timeout exceeded\r\n">>, reply(Sock)),
                ?assertEqual({error, closed}, gen_tcp:recv(Sock, 0, 2000))
            end}
        end
    ]}.

setup() ->
    {ok, _} = application:ensure_all_started(gen_smtp),
    {ok, _} = gen_smtp_server:start(
        smtp_server_capture,
        [
            {sessionoptions, [{callbackoptions, [{capture, self()}]}]},
            {domain, "localhost"},
            {port, ?PORT}
        ]
    ),
    {ok, Sock} = gen_tcp:connect("localhost", ?PORT, [binary, {active, false}, {packet, line}]),
    ?assertMatch(<<"220 ", _/binary>>, reply(Sock)),
    ?assertMatch(<<"250", _/binary>>, cmd(Sock, "EHLO client.example.com")),
    Sock.

cleanup(Sock) ->
    gen_tcp:close(Sock),
    gen_smtp_server:stop(gen_smtp_server).

%% The session process of the one connection.
session() ->
    [Session] = gen_smtp_server:sessions(gen_smtp_server),
    Session.

%% Opens a transaction, up to the 354.
start_data(Sock) ->
    ?assertMatch(<<"250 ", _/binary>>, cmd(Sock, "MAIL FROM:<sender@example.com>")),
    ?assertMatch(<<"250 ", _/binary>>, cmd(Sock, "RCPT TO:<rcpt@example.com>")),
    ?assertMatch(<<"354 ", _/binary>>, cmd(Sock, "DATA")).

%% The message the callback module received.
data() ->
    receive
        {data, Data} -> Data
    after 1000 -> error(no_message)
    end.

%% Sends a line and returns the reply to it.
cmd(Sock, Line) ->
    ok = gen_tcp:send(Sock, [Line, "\r\n"]),
    reply(Sock).

%% Reads one reply, joining the lines of a multi-line one.
reply(Sock) ->
    reply(Sock, <<>>).

reply(Sock, Acc) ->
    {ok, Line} = gen_tcp:recv(Sock, 0, 2000),
    case Line of
        <<_:3/binary, "-", _/binary>> -> reply(Sock, <<Acc/binary, Line/binary>>);
        _ -> <<Acc/binary, Line/binary>>
    end.
