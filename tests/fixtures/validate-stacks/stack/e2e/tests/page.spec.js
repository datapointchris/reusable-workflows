import { expect, test } from "@playwright/test";

test("the stack serves its page", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("The fixture stack is up");
});
