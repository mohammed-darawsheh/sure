import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["standard", "currency"];

  connect() {
    this.update();
  }

  update() {
    const fixedCurrency = this.standardTarget.value === "palestinian";
    if (fixedCurrency) this.currencyTarget.value = "JOD";
    this.currencyTarget.disabled = fixedCurrency;
  }
}
