<script>
  let count = $state(0);
</script>
<div id="island-counter-2" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-2" type="button" onclick={() => count -= 2}>-</button>
  <span id="count-val-2">{count}</span>
  <button id="inc-2" type="button" onclick={() => count += 2}>+</button>
</div>
