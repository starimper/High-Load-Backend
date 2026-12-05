import http from 'k6/http';
import { check } from 'k6';

const base = __ENV.BASE_URL || 'http://localhost:8080';
export const options = {
  scenarios: {
    ramp: {
      executor: 'ramping-arrival-rate',
      startRate: 50,
      timeUnit: '1s',
      preAllocatedVUs: 100,
      maxVUs: 600,
      stages: [
        { target: 100, duration: '1m' },
        { target: 500, duration: '2m' },
        { target: 1000, duration: '2m' },
        { target: 0, duration: '30s' },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<100', 'p(99)<150'],
  },
};

export function setup() {
  const keys = [];
  for (let i = 0; i < 100; i++) {
    const response = http.post(`${base}/v1/pastes`, JSON.stringify({ content: `seed-${i}`, ttl_seconds: 7200 }), {
      headers: { 'Content-Type': 'application/json', 'Idempotency-Key': `sis4-seed-${i}` },
    });
    check(response, { 'seed create returns 201': (r) => r.status === 201 });
    if (response.status !== 201) throw new Error(`seed creation failed: ${response.status}`);
    keys.push(response.json('key'));
  }
  return { keys };
}

export default function (data) {
  if (Math.random() < 0.05) {
    const create = http.post(`${base}/v1/pastes`, JSON.stringify({ content: `load-${__VU}-${__ITER}`, ttl_seconds: 3600 }), {
      headers: { 'Content-Type': 'application/json', 'Idempotency-Key': `sis4-${__VU}-${__ITER}-${Date.now()}` },
    });
    check(create, { 'create returns 201': (r) => r.status === 201 });
    return;
  }
  const key = data.keys[(__VU + __ITER) % data.keys.length];
  const read = http.get(`${base}/v1/pastes/${key}`);
  check(read, { 'read returns 200': (r) => r.status === 200 });
}
