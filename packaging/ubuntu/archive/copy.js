const button = document.querySelector('#copy');
if (navigator.clipboard) {
  button.hidden = false;
  button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(document.querySelector('#command').textContent);
      button.textContent = 'Copied';
    } catch {
      button.textContent = 'Select the command to copy';
    }
    setTimeout(() => { button.textContent = 'Copy'; }, 2200);
  });
}
