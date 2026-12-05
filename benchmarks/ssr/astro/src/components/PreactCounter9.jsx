/** @jsxImportSource preact */
import { useState } from 'preact/hooks';
export default function PreactCounter9() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter-9" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-9" type="button" onClick={() => setCount((c) => c - 9)}>-</button>
      <span id="count-val-9">{count}</span>
      <button id="inc-9" type="button" onClick={() => setCount((c) => c + 9)}>+</button>
    </div>
  );
}
