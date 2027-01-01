Line 59 of `tests/cloud-chat.sh` checks that the next small job takes over the session of the job that just ended, opens no second one and is counted as the second job in that chat.
Line 65 checks that the usage of the new job holds only what it used itself, so that nothing from the job before is counted twice.
Line 73 checks that a job which only reads does not take over a chat.
Line 83 checks that of two jobs started at once only one takes over the free chat and that they do not share a session.
Line 89 checks that a job whose message to the old chat was not confirmed gets a new chat instead.
