from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ("health_measurements", "0002_alter_healthmeasurement_measurement_type"),
    ]

    operations = [
        migrations.AddField(
            model_name="healthmeasurement",
            name="note",
            field=models.CharField(blank=True, default="", max_length=200),
        ),
    ]
