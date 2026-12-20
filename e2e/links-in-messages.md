# Web addresses in messages and chats are links

Every `http` or `https` address in a message body, a Progress note or a chat
message (the person's own and the agent's) is a link, with no special
formatting from the sender. A tap opens exactly the address that was sent. An
address that wraps over several lines on screen is one link: every line of it
opens the whole address. A line break in the sent text ends the address. Text
around links, selecting and copying don't change.

## Shared cases

The iPhone and iPad app and the web app use the same cases. `[ ]` marks the
linked span; it opens the same characters.

| # | Input | Linked spans |
|---|-------|--------------|
| 1 | `see http://a.b/c now` | `[http://a.b/c]` |
| 2 | `see https://a.b/c now` | `[https://a.b/c]` |
| 3 | `https://a.b/p/q?x=1&y=2#frag` | whole string |
| 4 | `https://a.b/a%20b%E2%9C%93?q=%2F` | whole string, href keeps `%20 %E2%9C%93 %2F` |
| 5 | `https://a.b/c/` | whole string, final slash kept |
| 6 | `go to https://a.b/c.` | `[https://a.b/c]` + `.` |
| 7 | `https://a.b/c,` | `[https://a.b/c]` + `,` |
| 8 | `https://a.b/c;` | `[https://a.b/c]` + `;` |
| 9 | `https://a.b/c:` | `[https://a.b/c]` + `:` |
| 10 | `https://a.b/c!` | `[https://a.b/c]` + `!` |
| 11 | `https://a.b/c?` | `[https://a.b/c]` + `?` |
| 12 | `https://a.b/c)` | `[https://a.b/c]` + `)` |
| 13 | `[https://a.b/c]` | `[` + `[https://a.b/c]` span + `]` |
| 14 | `"https://a.b/c"` | `"` + span + `"` |
| 15 | `'https://a.b/c'` | `'` + span + `'` |
| 16 | `<https://a.b/c>` | `<` + span + `>` |
| 17 | `https://a.b/c.),` | `[https://a.b/c]` + `.),` |
| 18 | `https://en.wikipedia.org/wiki/Foo_(bar)` | whole string (balanced) |
| 19 | `https://en.wikipedia.org/wiki/Foo_(bar).` | `[...Foo_(bar)]` + `.` |
| 20 | `https://en.wikipedia.org/wiki/Foo_(bar))` | `[...Foo_(bar)]` + `)` |
| 21 | `(see https://a.b/c)` | `(see ` + `[https://a.b/c]` + `)` |
| 22 | `(see https://en.wikipedia.org/wiki/Foo_(bar))` | `[...Foo_(bar)]` + `)` |
| 23 | `https://a.b/x https://c.d/y` | two links `[https://a.b/x]` `[https://c.d/y]` |
| 24 | `https://a.b/c` (start and end of text) | whole string |
| 25 | `https://a.b/c\nnext line` | `[https://a.b/c]` + `\nnext line` plain |
| 26 | `https://a.b/c\nhttps://a.b/d` | two links, not joined |
| 27 | `https://a.b/` + 220 chars of `a-z0-9-_` path, no spaces | one link, whole string |
| 28 | `https://bücher.example/straße?q=ü` | whole string, href unchanged (unicode kept) |
| 29 | `http://` | no link |
| 30 | `https://` | no link |
| 31 | `https://.` / `https:///x` | no link |
| 32 | `HTTPS://A.B` | whole string, href `HTTPS://A.B` |
| 33 | `Https://Example.COM/Path` | whole string, case kept |
| 34 | `ftp://a.b/c`, `mailto:a@b.c`, `www.a.b`, `a.b/c` | no link |
| A1 | `“https://a.b/c”`, `‘https://a.b/d’` | the address without the curly quotes |
| A2 | `Open: \nhttps://example.com/terminals/s/0123456789abcdef0123456789abcdef/` | the whole address, final slash kept |
| A3 | `https://a.b/c/.` | `[https://a.b/c/]` + `.` |
| A4 | case 27, wrapped on screen | every line opens the whole address |
| A5 | `**https://a.b/c/**`, `` `https://a.b/c/` ``, `[guide](https://a.b/c/)`, `https://a.b/__init__/x`, `https://a.b/*d*/x` | app only: formatting never changes the address that opens |

## Where the app differs

- A5: the app shows formatted text in requests, FYIs and Chat. Progress and the
  web app show text as written, so there `*` and backticks next to an address
  are ordinary characters.
- 28: the shown text is unchanged; the system opens the standard encoded form
  of the same address, `https://xn--bcher-kva.example/stra%C3%9Fe?q=%C3%BC`.
- 34: the app already linked `www.` addresses, and email addresses in request
  and FYI bodies. That stays, so the app's tests leave this case out.

## Tests

`UITests/MessageLinksUITests.swift` taps every line of every link in requests,
FYIs, Progress and Chat. Run it through `Scripts/verify.sh test` with
`HARKLIGHT_ONLY_TESTING=HarklightConversationUITests/MessageLinksUITests`.
Taps are recorded instead of leaving the app, except in one test that follows
the link into the browser and checks the path it requests from a local server.
