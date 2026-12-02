defmodule QlariusWeb.QaiLinkHTML do
  use QlariusWeb, :html

  def signin(assigns) do
    ~H"""
    <main class="min-h-screen flex flex-col items-center justify-center bg-base-200 dark:bg-base-300 px-4 py-10">
      <div class="w-full max-w-md rounded-3xl bg-base-100 p-7 sm:p-9 shadow-xl ring-1 ring-base-content/10 text-center space-y-5">
        <div class="flex flex-col items-center gap-3">
          <div class="h-16 w-16 overflow-hidden rounded-2xl shadow-md ring-1 ring-base-content/10">
            <img src="/images/qai_avatar.png" alt="Qai" class="h-full w-full object-cover" />
          </div>

          <h1 class="text-2xl font-bold tracking-tight text-base-content">
            Sign in to Qadabra
          </h1>

          <p class="max-w-sm text-sm leading-relaxed text-base-content/75">
            Tap below to continue from Qai Messages. You'll stay signed in on this device.
          </p>
        </div>

        <form method="post" action={~p"/go/signin/#{@token}"} class="space-y-3 pt-1">
          <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
          <button
            type="submit"
            class="btn btn-primary w-full rounded-full text-base font-semibold"
          >
            {@cta_label}
          </button>
        </form>

        <p class="text-xs leading-relaxed text-base-content/55">
          One-time link · expires {@validity_minutes} minutes after Qai sent it.
        </p>
      </div>
    </main>
    """
  end

  def signin_expired(assigns) do
    ~H"""
    <main class="min-h-screen flex flex-col items-center justify-center bg-base-200 dark:bg-base-300 px-4 py-10">
      <div class="w-full max-w-md rounded-3xl bg-base-100 p-7 sm:p-9 shadow-xl ring-1 ring-base-content/10 text-center space-y-5">
        <div class="flex flex-col items-center gap-3">
          <div class="h-16 w-16 overflow-hidden rounded-2xl shadow-md ring-1 ring-base-content/10">
            <img src="/images/qai_avatar.png" alt="Qai" class="h-full w-full object-cover" />
          </div>

          <h1 class="text-2xl font-bold tracking-tight text-base-content">
            Sign-in link expired
          </h1>

          <p class="max-w-sm text-sm leading-relaxed text-base-content/75">
            This one-time link has expired or was already used. Text
            <span class="font-semibold text-base-content">"sign in"</span>
            to Qai for a fresh link, or sign in directly below.
          </p>
        </div>

        <div class="pt-1">
          <a
            href={~p"/connect"}
            class="btn btn-primary w-full rounded-full text-base font-semibold"
          >
            Sign in to Qadabra
          </a>
        </div>
      </div>
    </main>
    """
  end
end
