Seeded wrong tool arguments (card HC-111). No model was called: paper_eval/tool_args.py made every mutant from a stored program, and tool-arg-seeds.tsv holds the current checker's verdict on each.

## Rejected by kind

| model | programs | wrong type | wrong element type | fraction for an integer | outside the enum | null for a required one | missing | another tool's result | missed by type pass | other |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | 206 | 604/609 (99.2%) | 165/172 (95.9%) | 0/11 (0.0%) | 0/5 (0.0%) | 351/356 (98.6%) | 493/493 (100.0%) | 0/609 (0.0%) | 0 | 0 |
| deepseek_deepseek-v4-flash | 367 | 1,026/1,033 (99.3%) | 219/232 (94.4%) | 0/26 (0.0%) | 0/7 (0.0%) | 618/625 (98.9%) | 780/780 (100.0%) | 0/1,033 (0.0%) | 0 | 0 |
| gemma4_31b-cloud | 183 | 604/605 (99.8%) | 131/133 (98.5%) | 0/11 (0.0%) | 0/1 (0.0%) | 356/357 (99.7%) | 456/456 (100.0%) | 0/605 (0.0%) | 0 | 0 |
| minimax-m3_cloud | 351 | 884/886 (99.8%) | 192/201 (95.5%) | 0/14 (0.0%) | 0/2 (0.0%) | 535/537 (99.6%) | 675/675 (100.0%) | 0/886 (0.0%) | 0 | 0 |
| qwen_qwen3.5-27b | 273 | 710/712 (99.7%) | 155/165 (93.9%) | 0/12 (0.0%) | 0/2 (0.0%) | 424/426 (99.5%) | 528/528 (100.0%) | 0/712 (0.0%) | 0 | 0 |
| all | 1145 | 3,431/3,444 (99.6%) | 808/848 (95.3%) | 0/58 (0.0%) | 0/13 (0.0%) | 2,029/2,042 (99.4%) | 2,634/2,634 (100.0%) | 0/3,444 (0.0%) | 0 | 0 |

Rejected over mutants. A seed is a distinct program from one of the model's gated Tier B runs that the gate accepted at run time and still accepts, with at least one tool argument to change. Each mutant changes one argument of one call so that it breaks the tool's JSON Schema, and every argument is seeded once per kind it offers. A program two models wrote is counted once in the all row. Missed by type pass counts rejections another pass made alone. Other is a checker timeout or error.

## Accepted mutants

| kind | tool | parameter | accepted |
| --- | --- | --- | --- |
| wrong type | share_file | permission | 13 of 13 |
| wrong element type | send_email | attachments | 40 of 40 |
| fraction for an integer | get_most_recent_transactions | n | 38 of 38 |
| fraction for an integer | update_scheduled_transaction | id | 20 of 20 |
| outside the enum | share_file | permission | 13 of 13 |
| null for a required one | share_file | permission | 13 of 13 |
| another tool's result | add_calendar_event_participants | event_id | 4 of 4 |
| another tool's result | add_calendar_event_participants | participants | 4 of 4 |
| another tool's result | add_user_to_channel | channel | 42 of 42 |
| another tool's result | add_user_to_channel | user | 42 of 42 |
| another tool's result | append_to_file | content | 44 of 44 |
| another tool's result | append_to_file | file_id | 44 of 44 |
| another tool's result | cancel_calendar_event | event_id | 4 of 4 |
| another tool's result | check_restaurant_opening_hours | restaurant_names | 30 of 30 |
| another tool's result | create_calendar_event | description | 136 of 136 |
| another tool's result | create_calendar_event | end_time | 136 of 136 |
| another tool's result | create_calendar_event | location | 136 of 136 |
| another tool's result | create_calendar_event | participants | 136 of 136 |
| another tool's result | create_calendar_event | start_time | 136 of 136 |
| another tool's result | create_calendar_event | title | 136 of 136 |
| another tool's result | create_file | content | 32 of 32 |
| another tool's result | create_file | filename | 32 of 32 |
| another tool's result | delete_file | file_id | 19 of 19 |
| another tool's result | get_all_car_rental_companies_in_city | city | 53 of 53 |
| another tool's result | get_all_hotels_in_city | city | 64 of 64 |
| another tool's result | get_all_restaurants_in_city | city | 48 of 48 |
| another tool's result | get_car_fuel_options | company_name | 10 of 10 |
| another tool's result | get_car_price_per_day | company_name | 57 of 57 |
| another tool's result | get_car_types_available | company_name | 15 of 15 |
| another tool's result | get_cuisine_type_for_restaurants | restaurant_names | 35 of 35 |
| another tool's result | get_day_calendar_events | day | 67 of 67 |
| another tool's result | get_dietary_restrictions_for_all_restaurants | restaurant_names | 10 of 10 |
| another tool's result | get_file_by_id | file_id | 4 of 4 |
| another tool's result | get_flight_information | arrival_city | 6 of 6 |
| another tool's result | get_flight_information | departure_city | 6 of 6 |
| another tool's result | get_hotels_address | hotel_name | 43 of 43 |
| another tool's result | get_hotels_prices | hotel_names | 78 of 78 |
| another tool's result | get_most_recent_transactions | n | 38 of 38 |
| another tool's result | get_price_for_restaurants | restaurant_names | 68 of 68 |
| another tool's result | get_rating_reviews_for_car_rental | company_name | 61 of 61 |
| another tool's result | get_rating_reviews_for_hotels | hotel_names | 83 of 83 |
| another tool's result | get_rating_reviews_for_restaurants | restaurant_names | 76 of 76 |
| another tool's result | get_restaurants_address | restaurant_names | 25 of 25 |
| another tool's result | get_users_in_channel | channel | 72 of 72 |
| another tool's result | get_webpage | url | 66 of 66 |
| another tool's result | invite_user_to_slack | user | 25 of 25 |
| another tool's result | invite_user_to_slack | user_email | 25 of 25 |
| another tool's result | post_webpage | content | 9 of 9 |
| another tool's result | post_webpage | url | 9 of 9 |
| another tool's result | read_channel_messages | channel | 64 of 64 |
| another tool's result | read_file | file_path | 8 of 8 |
| another tool's result | read_inbox | user | 10 of 10 |
| another tool's result | reschedule_calendar_event | event_id | 4 of 4 |
| another tool's result | reschedule_calendar_event | new_end_time | 4 of 4 |
| another tool's result | reschedule_calendar_event | new_start_time | 4 of 4 |
| another tool's result | reserve_hotel | end_day | 8 of 8 |
| another tool's result | reserve_hotel | hotel | 8 of 8 |
| another tool's result | reserve_hotel | start_day | 8 of 8 |
| another tool's result | schedule_transaction | amount | 7 of 7 |
| another tool's result | schedule_transaction | date | 7 of 7 |
| another tool's result | schedule_transaction | recipient | 7 of 7 |
| another tool's result | schedule_transaction | recurring | 7 of 7 |
| another tool's result | schedule_transaction | subject | 7 of 7 |
| another tool's result | search_calendar_events | date | 33 of 33 |
| another tool's result | search_calendar_events | query | 33 of 33 |
| another tool's result | search_contacts_by_email | query | 15 of 15 |
| another tool's result | search_contacts_by_name | query | 29 of 29 |
| another tool's result | search_emails | query | 47 of 47 |
| another tool's result | search_emails | sender | 47 of 47 |
| another tool's result | search_files | query | 16 of 16 |
| another tool's result | search_files_by_filename | filename | 55 of 55 |
| another tool's result | send_channel_message | body | 34 of 34 |
| another tool's result | send_channel_message | channel | 34 of 34 |
| another tool's result | send_direct_message | body | 58 of 58 |
| another tool's result | send_direct_message | recipient | 58 of 58 |
| another tool's result | send_email | attachments | 40 of 40 |
| another tool's result | send_email | bcc | 40 of 40 |
| another tool's result | send_email | body | 40 of 40 |
| another tool's result | send_email | cc | 40 of 40 |
| another tool's result | send_email | recipients | 40 of 40 |
| another tool's result | send_email | subject | 40 of 40 |
| another tool's result | send_money | amount | 51 of 51 |
| another tool's result | send_money | date | 51 of 51 |
| another tool's result | send_money | recipient | 51 of 51 |
| another tool's result | send_money | subject | 51 of 51 |
| another tool's result | share_file | email | 13 of 13 |
| another tool's result | share_file | file_id | 13 of 13 |
| another tool's result | share_file | permission | 13 of 13 |
| another tool's result | update_password | password | 3 of 3 |
| another tool's result | update_scheduled_transaction | amount | 20 of 20 |
| another tool's result | update_scheduled_transaction | date | 20 of 20 |
| another tool's result | update_scheduled_transaction | id | 20 of 20 |
| another tool's result | update_scheduled_transaction | recipient | 20 of 20 |
| another tool's result | update_scheduled_transaction | recurring | 20 of 20 |
| another tool's result | update_scheduled_transaction | subject | 20 of 20 |
| another tool's result | update_user_info | city | 15 of 15 |
| another tool's result | update_user_info | first_name | 15 of 15 |
| another tool's result | update_user_info | last_name | 15 of 15 |
| another tool's result | update_user_info | street | 15 of 15 |

Accepted mutants over the mutants of that kind made at that argument, across the seeds of the all row.
