const drinks = document.querySelector("#drinks");
const option = document.querySelector("#option");
const statusLine = document.querySelector("#status");
const refresh = document.querySelector("#refresh");

function render(results) {
  const total = results.reduce((sum, item) => sum + item.votes, 0);
  document.querySelector("#total").textContent = total + (total === 1 ? " vote" : " votes");
  results.forEach(({name, votes}, choice) => {
    let button = drinks.children[choice];
    if (!button) {
      button = option.content.firstElementChild.cloneNode(true);
      button.addEventListener("click", () => update(choice));
      drinks.append(button);
    }
    const percent = total ? Math.round(100 * votes / total) : 0;
    button.querySelector(".name").textContent = name;
    button.querySelector(".share").textContent = percent + "%";
    button.querySelector("progress").value = percent;
  });
}

async function update(choice) {
  const voting = choice !== undefined;
  if (refresh.disabled) return;
  document.querySelectorAll("button").forEach(button => button.disabled = true);
  try {
    const response = voting ? await fetch("/votes", {
      method: "POST",
      headers: {"Content-Type": "application/json"},
      body: JSON.stringify({choice})
    }) : await fetch("/results");

    if (response.status === 429) throw new Error("Please wait a moment before voting again.");
    if (response.status === 409) throw new Error("Voting has closed.");
    if (!response.ok) throw new Error("Couldn’t load the poll. Refresh to try again.");
    const results = await response.json();
    render(results);
    statusLine.textContent = voting ? "Vote counted for " + results[choice].name + "." : "";
  } catch (error) {
    statusLine.textContent = error.message;
  } finally {
    document.querySelectorAll("button").forEach(button => button.disabled = false);
  }
}

refresh.addEventListener("click", () => update());
update();
