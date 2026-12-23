import http from 'node:http';
import React from 'react';
import {renderToString} from 'react-dom/server';
import Order from './Order.jsx';

const server = http.createServer(async (req, res) => {
  if (req.method !== 'POST' || req.url !== '/render' || req.headers['content-type'] !== 'application/json') {
    res.writeHead(404).end(); return;
  }
  try {
    let size = 0;
    const chunks = [];
    for await (const chunk of req) {
      size += chunk.length;
      if (size > 131072) { res.writeHead(413).end(); return; }
      chunks.push(chunk);
    }
    const page = JSON.parse(Buffer.concat(chunks));
    if (page.component !== 'Orders/Show' || typeof page.props?.id !== 'string') {
      res.writeHead(400).end(); return;
    }
    res.setHeader('Content-Type', 'text/html; charset=utf-8');
    res.end(renderToString(<Order {...page.props}/>));
  } catch { if (!res.headersSent) res.writeHead(400); res.end(); }
});
server.requestTimeout = 5000;
server.maxConnections = 32;
server.listen(13714, '127.0.0.1');
