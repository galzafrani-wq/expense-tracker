const API = "/api";

const escapeHtml = (s) =>
  String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

async function load() {
  const [expenses, summary] = await Promise.all([
    fetch(`${API}/expenses`).then((r) => r.json()),
    fetch(`${API}/summary`).then((r) => r.json()),
  ]);

  document.getElementById("expenses").innerHTML = expenses
    .map(
      (e) => `<tr>
        <td>${e.spent_on}</td>
        <td>${escapeHtml(e.description)}</td>
        <td>${escapeHtml(e.category)}</td>
        <td>₪${Number(e.amount).toFixed(2)}</td>
        <td><button class="del" onclick="removeExpense(${e.id})">מחק</button></td>
      </tr>`
    )
    .join("");

  document.getElementById("summary").innerHTML = summary
    .map((s) => `<span class="chip">${escapeHtml(s.category)}: ₪${s.total.toFixed(2)} (${s.count})</span>`)
    .join("");
}

async function removeExpense(id) {
  await fetch(`${API}/expenses/${id}`, { method: "DELETE" });
  load();
}

document.getElementById("expense-form").addEventListener("submit", async (ev) => {
  ev.preventDefault();
  const data = Object.fromEntries(new FormData(ev.target));
  if (!data.spent_on) delete data.spent_on;
  data.amount = parseFloat(data.amount);
  await fetch(`${API}/expenses`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(data),
  });
  ev.target.reset();
  load();
});

load();
