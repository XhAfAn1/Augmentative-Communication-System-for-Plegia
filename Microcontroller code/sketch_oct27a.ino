
#define EMG_PIN A5

void setup() {
  Serial.begin(115200);
}

void loop() {
  int value = analogRead(EMG_PIN);

  Serial.println(value);

  delay(10);
}
