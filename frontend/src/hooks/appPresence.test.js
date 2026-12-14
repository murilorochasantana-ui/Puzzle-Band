import { test } from 'node:test';
import assert from 'node:assert/strict';
import { appStatusAt, updateAppPresence } from './appPresence.js';

const heartbeat = (ms) => JSON.stringify({ status: 'online', timestamp: new Date(ms).toISOString() });

test('sinal salvo recente conecta na abertura e expira pelo horario de envio', () => {
  const recent = updateAppPresence(null, heartbeat(0), true, 4_000);
  assert.equal(appStatusAt(recent, 4_000), 'online');
  assert.equal(appStatusAt(recent, 14_999), 'online');
  assert.equal(appStatusAt(recent, 15_000), 'offline');
  const stale = updateAppPresence(null, heartbeat(0), true, 15_000);
  assert.equal(appStatusAt(stale, 15_000), 'offline');
});

test('sinal a cada 5 s renova o prazo, offline e reconexao valem na hora', () => {
  const first = updateAppPresence(null, heartbeat(0), false, 0);
  const next = updateAppPresence(first, heartbeat(5_000), false, 5_000);
  assert.equal(appStatusAt(next, 19_999), 'online');
  assert.equal(appStatusAt(next, 20_000), 'offline');
  const offline = updateAppPresence(next, 'offline', false, 6_000);
  assert.equal(appStatusAt(offline, 6_000), 'offline');
  const back = updateAppPresence(offline, heartbeat(7_000), false, 7_000);
  assert.equal(appStatusAt(back, 7_000), 'online');
});

test('relogio adiantado no retido nao estende o prazo e sinal ao vivo usa hora local', () => {
  const future = updateAppPresence(null, heartbeat(60_000), true, 0);
  assert.equal(appStatusAt(future, 0), 'verificando');
  assert.equal(appStatusAt(future, 15_000), 'offline');
  const live = updateAppPresence(future, heartbeat(65_000), false, 5_000);
  assert.equal(appStatusAt(live, 5_000), 'online');
  assert.equal(appStatusAt(live, 20_000), 'offline');
  assert.equal(updateAppPresence(null, '{"status":"online","timestamp":"x"}', false, 0), null);
});

test('app antigo: online retido sem horario nao comprova conexao', () => {
  assert.equal(appStatusAt(null, 0), 'offline');
  const retained = updateAppPresence(null, 'online', true, 0);
  assert.equal(appStatusAt(retained, 0), 'verificando');
  const repeated = updateAppPresence(retained, 'online', true, 60_000);
  assert.equal(appStatusAt(repeated, 75_000), 'offline');
});

test('app antigo: so o online ao vivo confirma e renova a presenca a cada minuto', () => {
  const retained = updateAppPresence(null, 'online', true, 0);
  const live = updateAppPresence(retained, 'online', false, 30_000);
  assert.equal(appStatusAt(live, 30_000), 'online');
  const renewed = updateAppPresence(live, 'online', false, 90_000);
  assert.equal(appStatusAt(renewed, 164_999), 'online');
  const replay = updateAppPresence(renewed, 'online', true, 160_000);
  assert.equal(appStatusAt(replay, 165_000), 'offline');
  const back = updateAppPresence(replay, 'online', false, 170_000);
  assert.equal(appStatusAt(back, 170_000), 'online');
});

test('offline e limpeza do retido derrubam a presenca na hora', () => {
  const live = updateAppPresence(null, 'online', false, 0);
  for (const text of ['offline', '']) {
    assert.equal(appStatusAt(updateAppPresence(live, text, false, 100), 100), 'offline');
  }
  assert.equal(appStatusAt(updateAppPresence(null, 'offline', true, 0), 0), 'offline');
});

test('payload invalido nao muda a presenca nem adia a expiracao', () => {
  const live = updateAppPresence(null, 'online', false, 0);
  const invalid = updateAppPresence(live, 'erro', false, 50_000);
  assert.equal(appStatusAt(invalid, 50_000), 'online');
  assert.equal(appStatusAt(invalid, 75_000), 'offline');
});
