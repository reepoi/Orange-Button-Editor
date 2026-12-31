// Signing in with GitHub, for the tests that are about something else (sign-in.spec.mjs is about
// it): the popup comes straight back, and the function in auth/ gives good-token.
export async function fakeSignIn(page) {
  const context = page.context();
  await context.route("https://github.com/login/oauth/authorize?*", route => {
    const asked = new URL(route.request().url()).searchParams;
    return route.fulfill({ status: 302, headers: { location: `${asked.get("redirect_uri")}?code=c&state=${asked.get("state")}` } });
  });
  await context.route(/\/auth\/token$/, route => route.fulfill({ json: { token: "good-token", expiresIn: 28800 } }));
  await context.route(/\/auth\/signout$/, route => route.fulfill({ json: {} }));
}

// in the sign-in dialog
export const continueWithGitHub = page => page.getByRole("button", { name: "Continue with GitHub" }).click();
