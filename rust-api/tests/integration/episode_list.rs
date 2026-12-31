//! How podcast pages sort and filter episodes, shared by a user's devices.

use crate::harness::*;

const PATH: &str = "/api/data/episode_list_preferences";
const IMPORT: &str = "/api/data/episode_list_preferences/import";

async fn two_podcasts(app: &TestApp, user: &TestUser) -> (i32, i32) {
    let feed = |title: &str| Feed::new(title).episode(Episode::new(1));
    let a = app.subscribe(user, &app.feed("list-a.xml", &feed("Show A")), 1).await;
    let b = app.subscribe(user, &app.feed("list-b.xml", &feed("Show B")), 1).await;
    (a, b)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_default_and_a_podcasts_own_choice_are_kept_for_the_user() {
    let app = TestApp::new().await;
    let user = app.user("listener").await;
    let other = app.user("snoop").await;
    let (a, b) = two_podcasts(&app, &user).await;
    let get = |who| app.get(PATH).key(who).send();
    let set = |who, body: Value| app.put(PATH).key(who).json(&body).send();

    let none = json!({ "default_sort": null, "default_filter": null, "podcasts": [] });
    assert_eq!(get(&user).await.ok_json(), none);

    set(&user, json!({ "field": "sort", "value": "oldest" })).await.assert_ok();
    set(&user, json!({ "field": "filter", "value": "in_progress" })).await.assert_ok();
    set(&user, json!({ "podcast_id": a, "field": "sort", "value": "title_az" })).await.assert_ok();
    let saved = set(&user, json!({ "podcast_id": b, "field": "filter", "value": "played" })).await.ok_json();
    assert_eq!(saved, json!({
        "default_sort": "oldest", "default_filter": "in_progress",
        "podcasts": [
            { "podcast_id": a, "sort": "title_az", "filter": null },
            { "podcast_id": b, "sort": null, "filter": "played" },
        ],
    }));
    assert_eq!(get(&user).await.ok_json(), saved);
    assert_eq!(get(&other).await.ok_json(), none, "per user");

    // Clearing makes the podcast follow the default again.
    let cleared = set(&user, json!({ "podcast_id": a, "field": "sort", "value": null })).await.ok_json();
    assert_eq!(cleared["podcasts"], json!([{ "podcast_id": b, "sort": null, "filter": "played" }]));

    set(&other, json!({ "podcast_id": b, "field": "filter", "value": "all" })).await.assert_status(403);
    set(&user, json!({ "field": "sort", "value": "sideways" })).await.assert_status(400);
    set(&user, json!({ "field": "filter", "value": "hidden" })).await.assert_status(400);
    assert_eq!(get(&user).await.ok_json(), cleared, "refused changes change nothing");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_devices_choices_only_fill_in_what_is_unset() {
    let app = TestApp::new().await;
    let user = app.user("listener").await;
    let other = app.user("snoop").await;
    let (a, b) = two_podcasts(&app, &user).await;
    app.put(PATH).key(&user).json(&json!({ "podcast_id": a, "field": "sort", "value": "longest" })).send().await.assert_ok();

    let phone = json!({
        "default_sort": "oldest", "default_filter": null,
        "podcasts": [
            { "podcast_id": a, "sort": "shortest", "filter": "unplayed" },
            { "podcast_id": b, "sort": "newest", "filter": null },
            { "podcast_id": 999_999, "sort": "newest", "filter": null },
        ],
    });
    let expected = json!({
        "default_sort": "oldest", "default_filter": null,
        "podcasts": [
            { "podcast_id": a, "sort": "longest", "filter": "unplayed" },
            { "podcast_id": b, "sort": "newest", "filter": null },
        ],
    });
    assert_eq!(app.post(IMPORT).key(&user).json(&phone).send().await.ok_json(), expected);

    // A second device comes later: what is there stays.
    let tablet = json!({
        "default_sort": "newest", "default_filter": "played",
        "podcasts": [{ "podcast_id": b, "sort": "title_za", "filter": null }],
    });
    let after = app.post(IMPORT).key(&user).json(&tablet).send().await.ok_json();
    assert_eq!((&after["default_sort"], &after["default_filter"]), (&json!("oldest"), &json!("played")));
    assert_eq!(after["podcasts"], expected["podcasts"]);

    // Someone else's podcasts are left alone.
    let theirs = app.post(IMPORT).key(&other).json(&phone).send().await.ok_json();
    assert_eq!(theirs["podcasts"], json!([]));
    assert_eq!(app.get(PATH).key(&user).send().await.ok_json(), after);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_columns_are_added_to_an_older_database() {
    let app = TestApp::new().await;
    let user = app.user("listener").await;
    let columns = [
        ("UserSettings", "DefaultEpisodeSort"),
        ("UserSettings", "DefaultEpisodeFilter"),
        ("Podcasts", "EpisodeSort"),
        ("Podcasts", "EpisodeFilter"),
    ];
    for (table, column) in columns {
        exec(&app, &format!(r#"ALTER TABLE "{table}" DROP COLUMN {column}"#)).await;
    }
    rerun_migrations(&app, &["177"]).await;
    app.put(PATH).key(&user).json(&json!({ "field": "sort", "value": "oldest" })).send().await.assert_ok();
    // Running it again keeps what was chosen.
    rerun_migrations(&app, &["177"]).await;
    assert_eq!(app.get(PATH).key(&user).send().await.ok_json()["default_sort"], "oldest");
}
