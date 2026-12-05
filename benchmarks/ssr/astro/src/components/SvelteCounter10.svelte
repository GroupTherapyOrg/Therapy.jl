<script>
  let count = $state(0);
</script>
<div id="island-counter-10" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-10" type="button" onclick={() => count -= 10}>-</button>
  <span id="count-val-10">{count}</span>
  <button id="inc-10" type="button" onclick={() => count += 10}>+</button>
</div>
