# One delivery walk for the two compiled clients and their recording peer.
# Each step gives the last reply received, the final line on the wire and
# whether the client can count the message as accepted.
TLS_DELIVERY_STEPS = {
  {step: "data", after: "354 go on\r\n", last: "TLS client: recorded body\r\n.\r\n", accepted: false, rule: "fails before the final DATA reply"},
  {step: "quit", after: "250 queued\r\n", last: "TLS client: QUIT\r\n", accepted: true, rule: "keeps acceptance when QUIT fails"},
  {step: "cleanup", after: "221 bye\r\n", last: "TLS server: 221 bye\r\n", accepted: true, rule: "keeps acceptance when cleanup fails"},
}
