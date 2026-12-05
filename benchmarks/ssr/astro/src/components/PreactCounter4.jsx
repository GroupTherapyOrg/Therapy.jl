/** @jsxImportSource preact */
import { useState } from 'preact/hooks';
export default function PreactCounter4() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter-4" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-4" type="button" onClick={() => setCount((c) => c - 4)}>-</button>
      <span id="count-val-4">{count}</span>
      <button id="inc-4" type="button" onClick={() => setCount((c) => c + 4)}>+</button>
    </div>
  );
}
