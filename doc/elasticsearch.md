# ELASTICSEARCH

## Reservation cancellations

The booking and hour reports use the reservation creation date. They count active slots. Machine and space reports list their dates. Training and event reports use the first active date and sum the scheduled hours of the active slots. An event counts its reserved seats once. Canceling the last slot removes both occupancy documents.

Each indicator carries the original invoice's non-subscription sales after coupon allocation. Read turnover for one indicator at a time. Cancellation frees capacity. The separate member revenue report records actual credit notes on their creation dates, including refunds issued after the last slot was canceled.

Run the database migration before deploying the web and Sidekiq processes. Cancellation marks the reservation in PostgreSQL in the same transaction as the slot update. After commit, a worker updates the reservation in Elasticsearch. The nightly statistics job redispatches pending reservations, including ones missed during a Redis outage. The Rails console query `Reservation.where(statistics_pending: true).count` gives the backlog.

### Repairing older cancellations

Preview one reservation from the application container. The preview reports booking count, hours and turnover, or explains why the reservation was skipped. Run the second command to apply the repair.

```sh
RESERVATION_ID=123 bundle exec rails fablab:maintenance:repair_canceled_reservation_statistics
APPLY=1 RESERVATION_ID=123 bundle exec rails fablab:maintenance:repair_canceled_reservation_statistics
```

Omitting `RESERVATION_ID` considers reservations with a recorded cancellation, in batches. The task can be repeated after an interruption. It only replaces occupancy documents for each selected reservation and resource type.

For an active historical reservation, repair requires the surviving slot times, resource, statistics profile and an identifiable original invoice. A shared invoice with ambiguous allocation is reported for manual review. The task restores verifiable measures, resource IDs and dates. It takes historical age, group, resource label and similar dimensions from consistent surviving documents. Those fields stay empty when the snapshot is missing. Conflicting snapshots or more than 100 matching documents require inspection. Recovering deleted reservations, vanished links or earlier slot details that the database no longer holds requires a historical backup.

## Statistics

http://localhost:9200/stats/_mapping?pretty

    {
      "stats" : {
        "mappings" : {
          "machine" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "ca" : {
                "type" : "double"
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "machineId" : {
                "type" : "long"
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "reservationId" : {
                "type" : "long"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              }
            }
          },
          "project" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "components" : {
                "properties" : {
                  "id" : {
                    "type" : "long"
                  },
                  "name" : {
                    "type" : "string"
                  }
                }
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "licence" : {
                "type" : "object"
              },
              "machines" : {
                "properties" : {
                  "id" : {
                    "type" : "long"
                  },
                  "name" : {
                    "type" : "string"
                  }
                }
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "projectId" : {
                "type" : "long"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "themes" : {
                "properties" : {
                  "id" : {
                    "type" : "long"
                  },
                  "name" : {
                    "type" : "string"
                  }
                }
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              },
              "users" : {
                "type" : "long"
              }
            }
          },
          "training" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "ca" : {
                "type" : "double"
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "reservationId" : {
                "type" : "long"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "trainingDate" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "trainingId" : {
                "type" : "long"
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              }
            }
          },
          "subscription" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "ca" : {
                "type" : "double"
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "groupName" : {
                "type" : "string"
              },
              "invoiceItemId" : {
                "type" : "long"
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "planId" : {
                "type" : "long"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "subscriptionId" : {
                "type" : "long"
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              }
            }
          },
          "user" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              }
            }
          },
          "account" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              }
            }
          },
          "event" : {
            "properties" : {
              "age" : {
                "type" : "long"
              },
              "ca" : {
                "type" : "double"
              },
              "date" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "eventDate" : {
                "type" : "date",
                "format" : "dateOptionalTime"
              },
              "eventId" : {
                "type" : "long"
              },
              "gender" : {
                "type" : "string"
              },
              "group" : {
                "type" : "string"
              },
              "name" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "reservationId" : {
                "type" : "long"
              },
              "stat" : {
                "type" : "long"
              },
              "subType" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "type" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "userId" : {
                "type" : "long"
              },
              "ageRange" : {
                "type" : "string",
                "index" : "not_analyzed"
              },
              "eventTheme" : {
                "type" : "string",
                "index" : "not_analyzed"
              }
            }
          }
        }
      }
    }
