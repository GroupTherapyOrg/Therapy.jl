<script>
  let count = $state(0);
</script>
<div id="island-counter-9" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-9" type="button" onclick={() => count -= 9}>-</button>
  <span id="count-val-9">{count}</span>
  <button id="inc-9" type="button" onclick={() => count += 9}>+</button>
</div>
