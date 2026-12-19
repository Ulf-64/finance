defmodule FinTS.Challenge do
  @moduledoc """
  A TAN challenge from the bank (`HITAN`).

  Returned as `{:tan, challenge, session}` and passed to `:on_challenge`
  callbacks. Answer it with `FinTS.Dialog.submit_tan/4`: with the TAN the user
  entered, or without one for a `decoupled` challenge that is approved in the
  bank's app.

    * `:method` – security function (TAN method code), e.g. `"902"`
    * `:method_name` – display name of the method from the BPD, if known
    * `:text` – challenge text from the bank, UTF-8
    * `:image` – raw image bytes (photoTAN/QR), `nil` without an image
    * `:image_type` – MIME type of `:image`
    * `:decoupled` – `true` when the user approves in an app instead of
      entering a TAN
    * `:task_reference` – the bank's reference for this order
    * `:process` – `HKTAN` process of the answer (`"4"` for most challenges)
  """

  defstruct [
    :method,
    :method_name,
    :text,
    :image,
    :image_type,
    :task_reference,
    :process,
    decoupled: false
  ]

  @type t :: %__MODULE__{
          method: String.t() | nil,
          method_name: String.t() | nil,
          text: String.t() | nil,
          image: binary() | nil,
          image_type: String.t() | nil,
          task_reference: String.t() | nil,
          process: String.t() | nil,
          decoupled: boolean()
        }
end
