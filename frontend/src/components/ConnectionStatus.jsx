const BROKER_INFO = {
  conectando: { color: 'var(--status-warning)', ink: 'var(--status-warning-ink)', icon: '▲', label: 'conectando…' },
  conectado: { color: 'var(--status-good)', ink: 'var(--status-good-ink)', icon: '●', label: 'conectado' },
  desconectado: { color: 'var(--status-critical)', ink: 'var(--status-critical-ink)', icon: '⛔', label: 'desconectado' },
  erro: { color: 'var(--status-critical)', ink: 'var(--status-critical-ink)', icon: '⛔', label: 'erro' },
};

const BAND_INFO = {
  online: { color: 'var(--status-good)', ink: 'var(--status-good-ink)', icon: '●', label: 'online' },
  offline: { color: 'var(--status-critical)', ink: 'var(--status-critical-ink)', icon: '⛔', label: 'offline' },
  desconhecido: { color: 'var(--status-warning)', ink: 'var(--status-warning-ink)', icon: '▲', label: 'aguardando status' },
};

// Sem horario confiavel no retido, aguardamos confirmacao ao vivo pelo app.
const APP_INFO = {
  verificando: { color: 'var(--status-warning)', ink: 'var(--status-warning-ink)', icon: '▲', label: 'verificando conexão…' },
  online: { color: 'var(--status-good)', ink: 'var(--status-good-ink)', icon: '●', label: 'conectado' },
  offline: { color: 'var(--status-critical)', ink: 'var(--status-critical-ink)', icon: '⛔', label: 'desconectado' },
  sem_broker: { color: 'var(--status-warning)', ink: 'var(--status-warning-ink)', icon: '▲', label: 'sem informação (broker desconectado)' },
};

function appInfo(appStatus, brokerStatus) {
  if (brokerStatus !== 'conectado') return APP_INFO.sem_broker;
  return APP_INFO[appStatus] ?? APP_INFO.offline;
}

function Item({ title, info }) {
  return (
    <span className="connection-status__item" style={{ '--item-color': info.color, '--item-ink': info.ink }}>
      <span className="connection-status__icon" aria-hidden="true">{info.icon}</span>
      {title}: <strong>{info.label}</strong>
    </span>
  );
}

export default function ConnectionStatus({ brokerStatus, bandStatus, appStatus, error }) {
  return (
    <div className="connection-status">
      <Item title="Broker" info={BROKER_INFO[brokerStatus] ?? BROKER_INFO.desconectado} />
      <Item title="Pulseira" info={BAND_INFO[bandStatus] ?? BAND_INFO.desconhecido} />
      <Item title="App do cuidador" info={appInfo(appStatus, brokerStatus)} />
      {error && <span className="connection-status__error">{error}</span>}
    </div>
  );
}
