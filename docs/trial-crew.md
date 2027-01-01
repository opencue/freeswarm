It checks that a second small write job takes over the chat of the first one, which has just ended, without opening a new one (line 58).
It checks that the usage of the earlier job is not counted again for the job that took over its chat (line 64).
It checks that the fetched patch of the second job holds its own work and not that of the first (line 65).
It checks that of two jobs started at once only one takes over the free chat, and that they run in different sessions (line 82).
It checks that when a chat does not confirm the message, the new chat gets a start commit of its own, so both chats do not take the job for theirs (line 89).
