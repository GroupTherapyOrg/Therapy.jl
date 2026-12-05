/** @jsxImportSource preact */
import { useState } from 'preact/hooks';
export default function PreactCounter8() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter-8" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-8" type="button" onClick={() => setCount((c) => c - 8)}>-</button>
      <span id="count-val-8">{count}</span>
      <button id="inc-8" type="button" onClick={() => setCount((c) => c + 8)}>+</button>
    </div>
  );
}
