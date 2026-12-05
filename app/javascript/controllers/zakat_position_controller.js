import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["category", "section"];

  connect() {
    this.update();
  }

  update() {
    for (const section of this.sectionTargets) {
      const visible = section.dataset.categories.split(" ").includes(this.categoryTarget.value);
      section.hidden = !visible;
      section.disabled = !visible;
    }
  }
}
