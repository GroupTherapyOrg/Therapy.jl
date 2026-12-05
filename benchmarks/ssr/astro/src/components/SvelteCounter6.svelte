<script>
  let count = $state(0);
</script>
<div id="island-counter-6" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-6" type="button" onclick={() => count -= 6}>-</button>
  <span id="count-val-6">{count}</span>
  <button id="inc-6" type="button" onclick={() => count += 6}>+</button>
</div>
