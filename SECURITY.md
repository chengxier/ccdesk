# Security and privacy

Treat a pairing token like a password. The default endpoint is `http://127.0.0.1:8765/mcp`. Keep it on loopback and avoid forwarding the port. Grant observe-only access until input is needed. Even observe-only clients can see sensitive content. Review where your client sends screenshots, accessibility text and tool output.

Use dedicated test windows. Check the selected window and scope before issuing input. Stop the session if the wrong window appears. Stopping prevents further actions but cannot undo completed clicks. Revoke compromised pairings in the app and replace their client settings.

For a suspected security issue, contact the maintainer privately through the hosting platform when available. Otherwise open a minimal issue requesting a private channel. Omit exploit details, tokens, recordings, private window titles, configuration files and logs containing user content.
