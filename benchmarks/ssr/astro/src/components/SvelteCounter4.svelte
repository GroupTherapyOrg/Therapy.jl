<script>
  let count = $state(0);
</script>
<div id="island-counter-4" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-4" type="button" onclick={() => count -= 4}>-</button>
  <span id="count-val-4">{count}</span>
  <button id="inc-4" type="button" onclick={() => count += 4}>+</button>
</div>
