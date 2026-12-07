'use strict'

// Round 28 AC6 peer: Node.js LTS with Fastify serving the AC6 workload (INTERFACE.md):
// 1,000 filler routes plus /bench/json-decode-only and /bench/validated, as
// benchmarks/schema_contract_http_server.cr registers them. Reads PORT, MODE (tls|plain),
// TLS_CERT, TLS_KEY and BIND.

const fs = require('node:fs')
const Fastify = require('fastify')

const FILLER_ROUTE_COUNT = 1000
const mode = process.env.MODE || 'tls'
const port = Number.parseInt(process.env.PORT || '41021', 10)
const host = process.env.BIND || (mode === 'plain' ? '127.0.0.1' : '0.0.0.0')

// Amber's RequestContract as a JSON schema, compiled once by Fastify's Ajv.
const requestContract = {
  type: 'object',
  additionalProperties: false,
  required: ['request_id', 'account_id', 'email', 'quantity', 'active', 'priority', 'tags', 'note'],
  properties: {
    request_id: { type: 'string', minLength: 20, maxLength: 40 },
    account_id: { type: 'string', format: 'uuid' },
    email: { type: 'string', format: 'email' },
    quantity: { type: 'integer', minimum: 1, maximum: 100 },
    active: { type: 'boolean' },
    priority: { type: 'integer', enum: [1, 2, 3] },
    tags: { type: 'array', items: { type: 'string' } },
    note: { type: 'string', maxLength: 200 }
  }
}

// The reply, serialized by Fastify's compiled serializer (reply.serialize) in Amber's field order.
// It goes out as a Buffer so the Content-Type stays exactly Amber's "application/json": for an
// object or a string under a JSON type, Fastify appends "; charset=utf-8". Node turns a string
// into bytes before writing anyway, so the Buffer adds no work.
const acknowledgement = {
  type: 'object',
  properties: {
    request_id: { type: 'string' },
    account_id: { type: 'string' },
    quantity: { type: 'integer' },
    active: { type: 'boolean' },
    tag_count: { type: 'integer' }
  }
}

function tlsOptions () {
  if (mode !== 'tls') return null
  return {
    key: fs.readFileSync(process.env.TLS_KEY),
    cert: fs.readFileSync(process.env.TLS_CERT),
    minVersion: 'TLSv1.3',
    maxVersion: 'TLSv1.3',
    ciphers: 'TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_256_GCM_SHA384',
    honorCipherOrder: true,
    ecdhCurve: 'X25519:P-256',
    ALPNProtocols: ['http/1.1'],
    noDelay: true
  }
}

if (mode !== 'tls' && mode !== 'plain') {
  console.error(`MODE must be tls or plain, got ${mode}`)
  process.exit(1)
}

const app = Fastify({
  logger: false,
  https: tlsOptions(),
  keepAliveTimeout: 600000, // idle cells hold keep-alive connections for minutes
  ajv: {
    // Fastify's default removeAdditional drops unknown properties instead of refusing them;
    // RequestContract refuses them.
    customOptions: { removeAdditional: false }
  }
})

// A body Fastify cannot parse (malformed JSON) is invalid input too: 422, as the contract asks.
app.setErrorHandler((error, request, reply) => {
  const status = error.statusCode === 400 ? 422 : (error.statusCode || 500)
  reply.code(status).send()
})

function acknowledge (body) {
  return {
    request_id: body.request_id,
    account_id: body.account_id,
    quantity: body.quantity,
    active: body.active,
    tag_count: body.tags.length
  }
}

const fillerHandler = (request, reply) => {
  reply.header('content-type', 'text/plain').send('unused')
}
for (let index = 0; index < FILLER_ROUTE_COUNT; index++) {
  app.get(`/bench/filler/${index}/:id`, fillerHandler)
}

app.post('/bench/json-decode-only', { schema: { response: { 200: acknowledgement } } }, (request, reply) => {
  const body = request.body
  if (body === null || typeof body !== 'object' || !Array.isArray(body.tags)) {
    reply.code(422).send()
    return
  }
  reply.header('content-type', 'application/json').send(Buffer.from(reply.serialize(acknowledge(body))))
})

app.post('/bench/validated', {
  schema: { body: requestContract, response: { 200: acknowledgement } },
  attachValidation: true
}, (request, reply) => {
  if (request.validationError) {
    reply.code(422).send()
    return
  }
  reply.header('content-type', 'application/json').send(Buffer.from(reply.serialize(acknowledge(request.body))))
})

app.listen({ port, host }).then((address) => {
  console.log(`READY ${address} transport=${mode === 'tls' ? 'https' : 'http'} framework=node-fastify`)
}).catch((error) => {
  console.error(error)
  process.exit(1)
})
