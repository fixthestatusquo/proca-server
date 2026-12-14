defmodule ProcaWeb.Api.TargetsTest do
  use ProcaWeb.ConnCase

  import Ecto.Query
  import Proca.StoryFactory, only: [red_story: 0]

  alias Proca.{Factory, Repo, Target}

  @update """
  mutation Update($id: String, $externalId: String, $campaignId: Int, $input: TargetUpdateInput!) {
    updateTarget(id: $id, externalId: $externalId, campaignId: $campaignId, input: $input) {
      id name externalId locale area fields
      emails { email emailStatus }
    }
  }
  """

  @campaign_targets """
  query Campaign($name: String!) {
    campaign(name: $name) {
      targets {
        id name externalId
        ... on PrivateTarget { emails { email emailStatus } }
      }
    }
  }
  """

  @target """
  query Target($externalId: String, $campaignId: Int) {
    target(externalId: $externalId, campaignId: $campaignId) {
      id name
      ... on PrivateTarget { emails { email emailStatus } }
    }
  }
  """

  setup %{conn: conn} do
    story = red_story()

    target =
      Factory.insert(:target,
        campaign: story.red_campaign,
        external_id: "t-1",
        emails: [%Proca.TargetEmail{email: "keep@example.org"}]
      )

    Map.merge(story, %{conn: conn, target: target})
  end

  defp emails_of(id) do
    Repo.all(from(te in Proca.TargetEmail, where: te.target_id == ^id, order_by: te.email))
  end

  test "updates target attributes, addressed by external id", %{
    conn: conn,
    red_campaign: campaign,
    red_owner: owner
  } do
    assert %{"data" => %{"updateTarget" => updated}} =
             conn
             |> auth_api_post(
               %{
                 query: @update,
                 variables: %{
                   externalId: "t-1",
                   campaignId: campaign.id,
                   input: %{name: "New name", locale: "it", area: "IT", fields: ~s({"party":"x"})}
                 }
               },
               owner.user
             )
             |> json_response(200)

    assert updated["name"] == "New name"
    assert updated["locale"] == "it"
    assert updated["area"] == "IT"
    assert updated["fields"] |> Jason.decode!() == %{"party" => "x"}
  end

  test "updates one email status and leaves the other addresses untouched", %{
    conn: conn,
    target: target,
    red_owner: owner
  } do
    update = fn emails ->
      assert %{"data" => %{"updateTarget" => updated}} =
               conn
               |> auth_api_post(
                 %{
                   query: @update,
                   variables: %{
                     externalId: target.external_id,
                     campaignId: target.campaign_id,
                     input: %{emails: emails}
                   }
                 },
                 owner.user
               )
               |> json_response(200)

      Enum.sort(Enum.map(updated["emails"], &{&1["email"], &1["emailStatus"]}))
    end

    # new addresses are added, the existing one is left alone
    assert update.([%{email: "one@example.org"}, %{email: "two@example.org"}]) == [
             {"keep@example.org", "NONE"},
             {"one@example.org", "NONE"},
             {"two@example.org", "NONE"}
           ]

    # changing one address does not touch the others
    assert update.([%{email: "one@example.org", emailStatus: "INACTIVE"}]) == [
             {"keep@example.org", "NONE"},
             {"one@example.org", "INACTIVE"},
             {"two@example.org", "NONE"}
           ]

    assert length(emails_of(target.id)) == 3
  end

  test "can be addressed by id", %{conn: conn, target: target, red_owner: owner} do
    assert %{"data" => %{"updateTarget" => updated}} =
             conn
             |> auth_api_post(
               %{query: @update, variables: %{id: target.id, input: %{name: "By id"}}},
               owner.user
             )
             |> json_response(200)

    assert updated["name"] == "By id"
    assert updated["externalId"] == target.external_id
  end

  test "requires exactly one identifier", %{conn: conn, target: target, red_owner: owner} do
    assert %{"errors" => [error]} =
             conn
             |> auth_api_post(
               %{
                 query: @update,
                 variables: %{id: target.id, externalId: target.external_id, input: %{name: "x"}}
               },
               owner.user
             )
             |> json_response(200)

    assert error["message"] =~ "exactly one identifier"
  end

  test "is not allowed for a staffer of another org", %{
    conn: conn,
    target: target,
    yellow_owner: other
  } do
    assert %{"errors" => [error]} =
             conn
             |> auth_api_post(
               %{
                 query: @update,
                 variables: %{
                   externalId: target.external_id,
                   campaignId: target.campaign_id,
                   input: %{name: "Hijacked"}
                 }
               },
               other.user
             )
             |> json_response(200)

    assert error["extensions"]["code"] == "permission_denied"
    assert Target.one(external_id: target.external_id).name == target.name
  end

  test "campaign lead sees target emails", %{
    conn: conn,
    red_campaign: campaign,
    target: target,
    red_owner: owner
  } do
    assert %{"data" => %{"campaign" => %{"targets" => [t]}}} =
             conn
             |> auth_api_post(
               %{query: @campaign_targets, variables: %{name: campaign.name}},
               owner.user
             )
             |> json_response(200)

    assert t["id"] == target.id
    assert [%{"email" => email} | _] = t["emails"]
    assert email =~ "@"
  end

  test "public does not see target emails", %{
    conn: conn,
    red_campaign: campaign,
    yellow_owner: other
  } do
    assert %{"data" => %{"campaign" => %{"targets" => [t]}}} =
             conn
             |> auth_api_post(
               %{query: @campaign_targets, variables: %{name: campaign.name}},
               other.user
             )
             |> json_response(200)

    refute Map.has_key?(t, "emails")
  end

  test "single target query returns emails to the campaign lead", %{
    conn: conn,
    target: target,
    red_owner: owner
  } do
    assert %{"data" => %{"target" => t}} =
             conn
             |> auth_api_post(
               %{
                 query: @target,
                 variables: %{externalId: target.external_id, campaignId: target.campaign_id}
               },
               owner.user
             )
             |> json_response(200)

    assert t["id"] == target.id
    assert is_list(t["emails"])
  end

  test "external id without campaign id is rejected", %{
    conn: conn,
    target: target,
    red_owner: owner
  } do
    assert %{"errors" => [error]} =
             conn
             |> auth_api_post(
               %{
                 query: @update,
                 variables: %{externalId: target.external_id, input: %{name: "x"}}
               },
               owner.user
             )
             |> json_response(200)

    assert error["message"] =~ "external_id requires campaign_id"
  end

  test "external id is looked up in the given campaign only", %{
    conn: conn,
    target: target,
    red_owner: owner,
    yellow_campaign: other_campaign
  } do
    other =
      Factory.insert(:target,
        campaign: other_campaign,
        external_id: target.external_id,
        name: "Other campaign"
      )

    assert %{"data" => %{"target" => t}} =
             conn
             |> auth_api_post(
               %{
                 query: @target,
                 variables: %{externalId: target.external_id, campaignId: target.campaign_id}
               },
               owner.user
             )
             |> json_response(200)

    assert t["id"] == target.id
    refute t["id"] == other.id
  end
end
