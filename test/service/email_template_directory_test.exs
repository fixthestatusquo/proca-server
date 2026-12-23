defmodule Proca.EmailTemplateDirectoryTest do
  use Proca.DataCase
  alias Proca.Service.EmailTemplateDirectory
  alias Proca.Service.EmailTemplate
  alias Proca.{Org, Repo}
  alias Swoosh.Email

  setup do
    org = Factory.insert(:org)

    t = %EmailTemplate{
      name: "test",
      locale: "en",
      subject: "Hello {{firstName}}",
      html: "<p>Click here {{firstName}}: {{link}}.</p>",
      org_id: org.id
    }

    v = %{
      first_name: "Henry",
      link: "https://proca.app/123"
    }

    %{
      org: org,
      template1: {t, v}
    }
  end

  test "fetch local template", %{
    org: org,
    template1: {t, v}
  } do
    t2 = Repo.insert_and_notify!(t)

    assert t2.id != nil

    {:ok, t3} = EmailTemplateDirectory.by_name(org, t2.name, t2.locale)

    assert t3.id == t2.id
    assert t3.compiled != nil

    Ecto.Changeset.change(t3, subject: "Good day {{firstName}}")
    |> Repo.update_and_notify!()

    GenServer.call(EmailTemplateDirectory, :sync)

    {:ok, t4} = EmailTemplateDirectory.by_name(org, t2.name, t2.locale)
    assert t4.compiled != nil

    assert String.starts_with?(t4.subject, "Good day")

    email = Email.new(to: {"test", "test@proca.app"}, assigns: v)

    e2 = EmailTemplate.render(email, t4)
    assert e2.subject == "Good day Henry"
    assert e2.html_body == "<p>Click here Henry: https://proca.app/123.</p>"
    assert e2.text_body == nil
  end

  # TestEmailBackend.list_templates plays the templates stored in the email account
  # (it always has "thank_you")
  describe "templates in the email account belong to the org that owns the account" do
    setup %{org: org, template1: {t, _}} do
      instance = Org.one([:instance])
      system_backend = Factory.insert(:email_backend, org: instance)

      Repo.insert!(t)

      %{
        instance: use_backend(instance, system_backend),
        system_org: use_backend(org, system_backend)
      }
    end

    test "org on the system backend lists only its own templates", %{system_org: org} do
      assert EmailTemplateDirectory.list_names(org) == ["test@en"]
    end

    test "org on the system backend does not find the instance's templates by name", %{
      system_org: org
    } do
      assert {:ok, %{name: "test"}} = EmailTemplateDirectory.by_name_reload(org, "test", "en")
      assert EmailTemplateDirectory.by_name_reload(org, "thank_you", "en") == :not_found
    end

    test "instance org lists and finds the templates in its account", %{instance: instance} do
      assert "thank_you" in EmailTemplateDirectory.list_names(instance)

      assert {:ok, %{name: "thank_you"}} =
               EmailTemplateDirectory.by_name_reload(instance, "thank_you")
    end

    test "org with its own account lists and finds the templates in it", %{org: org} do
      org = use_backend(org, Factory.insert(:email_backend, org: org))
      names = EmailTemplateDirectory.list_names(org)

      assert "test@en" in names
      assert "thank_you" in names
      assert {:ok, %{name: "thank_you"}} = EmailTemplateDirectory.by_name_reload(org, "thank_you")
    end

    test "ownership is checked on the account used for sending", %{
      system_org: org,
      instance: instance
    } do
      own = Factory.insert(:email_backend, org: org)

      # the instance's templates are already cached
      EmailTemplateDirectory.load_templates_sync(instance)

      # sends through its own transactional account
      sending = Org.for_transactional_email(%{org | transactional_email_backend: own})
      assert sending.email_backend.id == own.id

      assert {:ok, %{name: "thank_you"}} =
               EmailTemplateDirectory.by_name_reload(sending, "thank_you")

      # over the budget: back to the system account
      own = %{own | transactional_email_budget: 0}
      sending = Org.for_transactional_email(%{org | transactional_email_backend: own})
      assert sending.email_backend.id == instance.email_backend.id
      assert EmailTemplateDirectory.by_name_reload(sending, "thank_you") == :not_found
    end
  end

  defp use_backend(org, service) do
    org
    |> Ecto.Changeset.change(email_backend_id: service.id)
    |> Repo.update!()
    |> Repo.preload([:email_backend], force: true)
  end
end
