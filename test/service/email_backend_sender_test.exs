defmodule Proca.Service.EmailBackendSenderTest do
  use Proca.DataCase
  alias Proca.Factory
  alias Proca.Service.EmailBackend
  alias Swoosh.Email

  # org that owns the backend (like the system org)
  defp system_org(sending_from) do
    org = Factory.insert(:org, email_from: "system@proca.app")
    backend = Factory.insert(:email_backend, org: org, sending_from: sending_from)
    %{org | email_backend: backend}
  end

  # org that sends through another org's backend
  defp org_via(system, attrs) do
    Factory.insert(:org, attrs)
    |> Map.put(:email_backend, system.email_backend)
  end

  describe "determine_sender/2, org sends via another org's backend" do
    test "sends from the sending address, Reply-To is the org's email_from" do
      system = system_org(nil)
      org = org_via(system, email_from: "info@org.eu", reply_enabled: true)

      email = EmailBackend.determine_sender(Email.new(), org)

      assert email.from == {org.title, "system@proca.app"}
      assert email.headers["Reply-To"] == "info@org.eu"
    end

    test "uses the backend's sending_from when set" do
      system = system_org("noreply@proca.app")
      org = org_via(system, email_from: "info@org.eu", reply_enabled: true)

      email = EmailBackend.determine_sender(Email.new(), org)

      assert email.from == {org.title, "noreply@proca.app"}
      assert email.headers["Reply-To"] == "info@org.eu"
    end

    test "no Reply-To when reply_enabled is off" do
      system = system_org(nil)
      org = org_via(system, email_from: "info@org.eu", reply_enabled: false)

      email = EmailBackend.determine_sender(Email.new(), org)

      assert email.from == {org.title, "system@proca.app"}
      refute Map.has_key?(email.headers, "Reply-To")
    end

    test "no Reply-To when the org has no email_from" do
      system = system_org(nil)
      org = org_via(system, email_from: nil, reply_enabled: true)

      email = EmailBackend.determine_sender(Email.new(), org)

      assert email.from == {org.title, "system@proca.app"}
      refute Map.has_key?(email.headers, "Reply-To")
    end
  end

  describe "determine_sender/2, org sends via its own backend" do
    test "sends from the org's email_from, no Reply-To" do
      org = Factory.insert(:org, email_from: "info@org.eu", reply_enabled: true)
      backend = Factory.insert(:email_backend, org: org)
      org = %{org | email_backend: backend}

      email = EmailBackend.determine_sender(Email.new(), org)

      assert email.from == {org.title, "info@org.eu"}
      refute Map.has_key?(email.headers, "Reply-To")
    end
  end
end
