/** @jsxImportSource preact */
import { useState } from 'preact/hooks';
export default function PreactCounter2() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter-2" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-2" type="button" onClick={() => setCount((c) => c - 2)}>-</button>
      <span id="count-val-2">{count}</span>
      <button id="inc-2" type="button" onClick={() => setCount((c) => c + 2)}>+</button>
    </div>
  );
}
