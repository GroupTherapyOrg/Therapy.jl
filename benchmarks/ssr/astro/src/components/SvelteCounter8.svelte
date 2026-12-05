<script>
  let count = $state(0);
</script>
<div id="island-counter-8" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-8" type="button" onclick={() => count -= 8}>-</button>
  <span id="count-val-8">{count}</span>
  <button id="inc-8" type="button" onclick={() => count += 8}>+</button>
</div>
