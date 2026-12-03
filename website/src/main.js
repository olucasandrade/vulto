const toast = document.querySelector('#toast');
let toastTimer;

function showToast(message) {
  window.clearTimeout(toastTimer);
  toast.textContent = message;
  toastTimer = window.setTimeout(() => { toast.textContent = ''; }, 3800);
}

document.querySelector('#copy-command').addEventListener('click', async () => {
  const command = document.querySelector('#clone-command').textContent;
  try {
    await navigator.clipboard.writeText(command);
    showToast('Clone command copied.');
  } catch {
    const selection = window.getSelection();
    const range = document.createRange();
    range.selectNodeContents(document.querySelector('#clone-command'));
    selection.removeAllRanges();
    selection.addRange(range);
    showToast('Command selected. Press ⌘C to copy.');
  }
});
