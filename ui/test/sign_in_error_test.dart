import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/account.dart";

// Error texts shaped as the core reports them (FRB AnyhowException).
void main() {
  test("sign-in errors become short text, never the core's", () {
    check(
      signInError(
        "AnyhowException(m.login.password\n\nCaused by:\n    the server returned an error: [403 / M_FORBIDDEN] Invalid username or password)",
        SignInStep.password,
      ),
    ).equals("Wrong password");
    check(
      signInError(
        "AnyhowException(discovery\n\nCaused by:\n    error sending request for url (https://mx.beeper.com/.well-known/matrix/client))",
        SignInStep.password,
      ),
    ).equals("Can't reach that server");
    check(
      signInError(
        "AnyhowException(POST /user/login/response: HTTP 400 Bad Request: {})",
        SignInStep.code,
      ),
    ).equals("Wrong or expired code");
    check(
      signInError("AnyhowException(something new)", SignInStep.requestCode),
    ).equals("Couldn't send a code. Try again.");
    check(
      signInError(
        "[429 / M_LIMIT_EXCEEDED] Too Many Requests",
        SignInStep.password,
      ),
    ).equals("Too many tries. Wait a minute and try again.");
  });
}
