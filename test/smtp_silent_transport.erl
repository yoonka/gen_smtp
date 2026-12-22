%% A transport for tests of the message reader, whose socket is a process:
%% recv/3 tells that process the timeout it was called with, as {recv,
%% Timeout}, and times out at once.
-module(smtp_silent_transport).

-export([recv/3]).

recv(Pid, _Length, Timeout) ->
    Pid ! {recv, Timeout},
    {error, timeout}.
