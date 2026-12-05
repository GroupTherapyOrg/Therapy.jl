/** @jsxImportSource preact */
import { useState } from 'preact/hooks';

export default function PreactCounter() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter" style="display:flex;gap:12px;align-items:center;">
      <button id="dec" type="button" onClick={() => setCount((c) => c - 1)}>-</button>
      <span id="count-val">{count}</span>
      <button id="inc" type="button" onClick={() => setCount((c) => c + 1)}>+</button>
    </div>
  );
}
