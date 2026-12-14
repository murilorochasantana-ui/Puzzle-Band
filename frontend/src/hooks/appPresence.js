import { parseAppPresence } from './parseMessages.js';

// Tres intervalos de 5 s. O app antigo envia texto puro a cada 60 s.
const APP_TIMEOUT_MS = 15_000;
const LEGACY_TIMEOUT_MS = 75_000;

export function updateAppPresence(previous, text, retained, receivedAt) {
  if (text === '') return null;
  const message = parseAppPresence(text);
  if (!message) return previous;
  if (message.status === 'offline') return null;
  if (retained && previous) return previous;

  const { sentAt } = message;
  const timeout = sentAt === null ? LEGACY_TIMEOUT_MS : APP_TIMEOUT_MS;
  // Ao vivo usamos o relogio local, mesmo se o celular estiver desajustado.
  if (!retained) return { status: 'online', expiresAt: receivedAt + timeout };
  if (sentAt === null || sentAt > receivedAt) {
    return { status: 'verificando', expiresAt: receivedAt + timeout };
  }
  // Abrir o painel nunca renova o prazo de um sinal salvo pelo broker.
  if (receivedAt - sentAt >= timeout) return null;
  return { status: 'online', expiresAt: sentAt + timeout };
}

export function appStatusAt(presence, now) {
  if (!presence || now >= presence.expiresAt) return 'offline';
  return presence.status;
}
