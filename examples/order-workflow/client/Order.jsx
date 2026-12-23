import React, {useEffect, useState} from 'react';
import {router} from '@inertiajs/react';

export default function Order({id, events}) {
  const [following, setFollowing] = useState(false);
  const [updates, setUpdates] = useState([]);
  useEffect(() => {
    setUpdates([]);
    if (!following) return;
    const source = new EventSource('/orders/' + encodeURIComponent(id) + '/events');
    source.addEventListener('order', message => {
      const row = JSON.parse(message.data);
      setUpdates(prev => prev.some(e => e.generation === row.generation) ? prev : [...prev, row]);
      if (row.stage === 'complete' || row.stage === 'failed') source.close();
    });
    return () => source.close();
  }, [id, following]);
  const history = events || updates.length ? Array.from(new Map([...(events || []), ...updates]
    .map(e => [e.generation, e])).values()).sort((a,b) => a.generation-b.generation) : null;
  return <main><h1>Order {id}</h1>{history ? <ol>{history.map(e =>
    <li key={e.generation}>{e.stage} · attempt {e.attempt}</li>)}</ol> : <p>Loading history…</p>}
    <button onClick={() => router.reload()}>Refresh status</button>{' '}
    <button aria-pressed={following} onClick={() => setFollowing(f => !f)}>{following ? 'Stop updates' : 'Follow live'}</button></main>;
}
