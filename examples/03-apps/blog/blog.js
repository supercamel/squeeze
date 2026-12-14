const statusLine = document.querySelector("#status");
const form = document.querySelector("form");
const logout = document.querySelector("#logout");

// Recheck access if the browser restores an old page from memory.
window.addEventListener("pageshow", event => {
  if (event.persisted) location.replace("/");
});

if (form) {
  const password = form.elements.password;
  const submit = form.querySelector(".primary");

  document.querySelector("#reveal").addEventListener("click", event => {
    password.type = password.type === "password" ? "text" : "password";
    event.currentTarget.textContent = password.type === "password" ? "Show" : "Hide";
  });

  document.querySelector("#fill").addEventListener("click", () => {
    form.elements.username.value = document.querySelector("#user").textContent;
    password.value = document.querySelector("#pass").textContent;
    statusLine.textContent = "";
    submit.focus();
  });

  form.addEventListener("submit", async event => {
    event.preventDefault();
    submit.disabled = true;
    statusLine.textContent = "";
    try {
      const response = await fetch("/login", {
        method: "POST",
        headers: {"Content-Type": "application/json"},
        body: JSON.stringify(Object.fromEntries(new FormData(form)))
      });
      if (response.ok) {
        form.reset();
        location.replace("/journal");
        return;
      }
      if (response.status === 429) {
        statusLine.textContent = "Please wait a moment before trying again.";
      } else if (response.status === 403) {
        statusLine.textContent = "Check your username and password and try again.";
        password.select();
      } else {
        statusLine.textContent = "Couldn’t sign in. Please try again.";
      }
    } catch {
      statusLine.textContent = "Couldn’t reach the journal. Check your connection.";
    }
    submit.disabled = false;
  });
}

if (logout) {
  logout.addEventListener("click", async () => {
    logout.disabled = true;
    try {
      const response = await fetch("/logout", {method: "POST"});
      if (response.ok || response.status === 403) {
        location.replace("/");
        return;
      }
    } catch {
      // Keep the journal visible so the reader can retry.
    }
    statusLine.textContent = "Couldn’t sign out. Please try again.";
    logout.disabled = false;
  });
}
